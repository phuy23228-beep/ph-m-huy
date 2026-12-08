import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'db.dart';

class Lib extends ChangeNotifier {
  void bump() => notifyListeners();
}

class Player extends ChangeNotifier {
  // Equalizer chỉ có trên Android (just_audio không hỗ trợ EQ trên iOS)
  final AndroidEqualizer? eq = Platform.isAndroid ? AndroidEqualizer() : null;
  late final AudioPlayer ap = AudioPlayer(
    audioPipeline: eq != null ? AudioPipeline(androidAudioEffects: [eq!]) : null,
  );
  int xfade = 0; // giây; 0 = tắt
  double userVolume = 1.0;
  double _factor = 1.0;
  bool eqOn = false;
  List<double> eqGains = [];
  AndroidEqualizerParameters? _eqp;
  ConcatenatingAudioSource? cs;
  List<Song> queue = [];
  Timer? _sleep;
  Timer? _saveTimer;
  Timer? _statsTimer;
  DateTime? sleepAt;
  int? sleepMinutes;
  int? _counted;
  int _pendingMs = 0;
  bool _ready = false;

  Song? get current {
    final i = ap.currentIndex;
    return i != null && i >= 0 && i < queue.length ? queue[i] : null;
  }

  AudioSource _src(Song s) => AudioSource.file(s.file,
      tag: MediaItem(
        id: '${s.id}',
        title: s.title,
        artist: s.artist,
        album: s.album,
        duration: Duration(milliseconds: s.duration),
        artUri: s.cover != null ? Uri.file(s.cover!) : null,
      ));

  Future<void> init() async {
    ap.currentIndexStream.listen((i) {
      notifyListeners();
      if (_ready) _count(i);
    });
    for (final s in [ap.playerStateStream, ap.shuffleModeEnabledStream, ap.loopModeStream, ap.speedStream]) {
      s.listen((_) => notifyListeners());
    }
    // Cập nhật thời lượng vào DB nếu lúc import chưa đọc được
    ap.durationStream.listen((d) {
      final i = ap.currentIndex;
      if (d != null && d.inMilliseconds > 0 && i != null && i >= 0 && i < queue.length && queue[i].duration == 0) {
        final ms = d.inMilliseconds;
        final cur = queue[i];
        queue[i] = Song({...cur.m, 'duration': ms});
        Db.d.update('songs', {'duration': ms}, where: 'id=?', whereArgs: [cur.id]);
        notifyListeners();
      }
    });
    // File hỏng: bỏ qua sang bài kế tiếp
    ap.playbackEventStream.listen((_) {}, onError: (Object e, StackTrace st) {
      if (ap.hasNext) ap.seekToNext();
    });
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => save());
    // Thống kê thời gian nghe: cộng 1 giây mỗi lần khi đang thực sự phát
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (ap.playing && ap.processingState == ProcessingState.ready) {
        _pendingMs += 1000;
        if (_pendingMs >= 10000) flushStats();
      }
    });
    ap.playingStream.listen((p) {
      if (!p) flushStats();
    });
    await reloadSettings();
    ap.positionStream.listen(_fade);
    await _restore();
    _ready = true;
  }

  Future<void> reloadSettings() async {
    xfade = (int.tryParse(await Db.get('xfade') ?? '') ?? 0).clamp(0, 12);
    userVolume = (double.tryParse(await Db.get('volume') ?? '') ?? 1.0).clamp(0.0, 1.0);
    eqOn = await Db.get('eq_on') == '1';
    eqGains = [
      for (final s in (await Db.get('eq_gains') ?? '').split(','))
        if (double.tryParse(s) != null) double.parse(s)
    ];
    _factor = 1.0;
    await ap.setVolume(userVolume);
    await _applyEq();
    notifyListeners();
  }

  @override
  void dispose() {
    _sleep?.cancel();
    _saveTimer?.cancel();
    _statsTimer?.cancel();
    ap.dispose();
    super.dispose();
  }

  void _count(int? i) {
    if (i == null || i < 0 || i >= queue.length || i == _counted) return;
    _counted = i;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = queue[i].id;
    Db.d.rawUpdate('UPDATE songs SET plays=plays+1, last_played=? WHERE id=?', [now, id]);
    Db.d.insert('history', {'song_id': id, 'ts': now});
  }

  Future<void> refreshSong(int id) async {
    final rows = await Db.songs(where: 'id=?', args: [id]);
    if (rows.isEmpty) return;
    final updated = rows.first;
    var changed = false;
    for (var i = 0; i < queue.length; i++) {
      if (queue[i].id == id) {
        queue[i] = updated;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> play(List<Song> list, int index) async {
    if (list.isEmpty) return;
    final idx = index.clamp(0, list.length - 1);
    queue = List.of(list);
    cs = ConcatenatingAudioSource(children: queue.map(_src).toList());
    _counted = null;
    _factor = 1.0;
    await ap.setVolume(userVolume);
    try {
      await ap.setAudioSource(cs!, initialIndex: idx, initialPosition: Duration.zero);
      _count(idx);
      _applyEq();
      ap.play();
    } catch (_) {
      if (ap.hasNext) {
        await ap.seekToNext();
        ap.play();
      }
    }
    notifyListeners();
    save();
  }

  Future<void> enqueue(Song s) async {
    if (cs == null || queue.isEmpty) return play([s], 0);
    queue.add(s);
    await cs!.add(_src(s));
    notifyListeners();
    save();
  }

  Future<void> removeAt(int i) async {
    if (cs == null || i < 0 || i >= queue.length) return;
    if (queue.length == 1) {
      await clear();
      return;
    }
    if (_counted != null) {
      if (i == _counted) {
        _counted = null;
      } else if (i < _counted!) {
        _counted = _counted! - 1;
      }
    }
    queue.removeAt(i);
    await cs!.removeAt(i);
    notifyListeners();
    save();
  }

  Future<void> removeSongsByIds(Set<int> ids) async {
    if (ids.isEmpty || queue.isEmpty) return;
    final remaining = queue.where((s) => !ids.contains(s.id)).toList();
    if (remaining.isEmpty) {
      await clear();
      return;
    }
    if (current != null && ids.contains(current!.id)) {
      await clear();
      return;
    }
    for (var i = queue.length - 1; i >= 0; i--) {
      if (ids.contains(queue[i].id)) {
        await removeAt(i);
      }
    }
  }

  Future<void> clear() async {
    await ap.stop();
    queue = [];
    cs = null;
    _counted = null;
    notifyListeners();
    save();
  }

  void toggleShuffle() => ap.setShuffleModeEnabled(!ap.shuffleModeEnabled);
  void cycleLoop() => ap.setLoopMode(LoopMode.values[(ap.loopMode.index + 1) % 3]);

  void setSleep(Duration? d) {
    _sleep?.cancel();
    sleepAt = null;
    sleepMinutes = d?.inMinutes;
    if (d != null) {
      sleepAt = DateTime.now().add(d);
      _sleep = Timer(d, () {
        ap.pause();
        sleepAt = null;
        sleepMinutes = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  // ----- Chuyển bài mờ dần (fade out cuối bài, fade in đầu bài kế) -----
  double _curve(double f) => sin(f * pi / 2);

  void setXfade(int s) {
    xfade = s;
    Db.set('xfade', '$s');
    _factor = 1;
    ap.setVolume(userVolume);
    notifyListeners();
  }

  void setUserVolume(double v) {
    userVolume = v;
    ap.setVolume(v * _curve(_factor));
    notifyListeners();
  }

  void _fade(Duration pos) {
    if (xfade == 0 || !ap.playing) return;
    final dur = ap.duration;
    final x = xfade * 1000;
    var f = 1.0;
    if (dur != null && dur.inMilliseconds > x * 2.5) {
      if (pos.inMilliseconds < x) f = pos.inMilliseconds / x;
      final rem = dur.inMilliseconds - pos.inMilliseconds;
      if (rem < x && (ap.hasNext || ap.loopMode == LoopMode.all)) f = min(f, rem / x);
    }
    f = f.clamp(0.0, 1.0);
    if (f == _factor || ((f - _factor).abs() < .03 && f > 0 && f < 1)) return;
    _factor = f;
    ap.setVolume(userVolume * _curve(f));
  }

  // ----- Equalizer (Android) -----
  Future<AndroidEqualizerParameters?> eqParams() async {
    if (eq == null || cs == null) return null;
    try {
      final p = await eq!.parameters.timeout(const Duration(seconds: 3));
      _eqp = p;
      if (eqGains.length != p.bands.length) eqGains = [for (final b in p.bands) b.gain];
      return p;
    } catch (_) {
      return null;
    }
  }

  Future<void> setEqOn(bool v) async {
    eqOn = v;
    notifyListeners();
    await eq?.setEnabled(v);
    await Db.set('eq_on', v ? '1' : '0');
  }

  void setEqGain(int i, double g) {
    if (i < 0 || i >= eqGains.length) return;
    final p = _eqp;
    final clamped = p != null ? g.clamp(p.minDecibels, p.maxDecibels).toDouble() : g;
    eqGains[i] = clamped;
    if (p != null && i < p.bands.length) {
      p.bands[i].setGain(clamped);
    }
    notifyListeners();
  }

  Future<void> saveEq() => Db.set('eq_gains', eqGains.join(','));

  Future<void> _applyEq() async {
    final e = eq;
    if (e == null) return;
    try {
      await e.setEnabled(eqOn);
      final p = await e.parameters.timeout(const Duration(seconds: 3));
      _eqp = p;
      for (var i = 0; i < p.bands.length && i < eqGains.length; i++) {
        await p.bands[i].setGain(eqGains[i].clamp(p.minDecibels, p.maxDecibels).toDouble());
      }
    } catch (_) {}
  }

  Future<void> flushStats() async {
    final ms = _pendingMs;
    if (ms == 0) return;
    _pendingMs = 0;
    final day = dayKey(DateTime.now());
    await Db.d.transaction((t) async {
      final n = await t.rawUpdate('UPDATE daily_stats SET ms=ms+? WHERE day=?', [ms, day]);
      if (n == 0) await t.insert('daily_stats', {'day': day, 'ms': ms});
    });
  }

  Future<void> save() async {
    await flushStats();
    if (!_ready) return;
    await Db.set('queue', queue.map((s) => s.id).join(','));
    await Db.set('index', '${ap.currentIndex ?? 0}');
    await Db.set('pos', '${ap.position.inMilliseconds}');
    await Db.set('shuffle', ap.shuffleModeEnabled ? '1' : '0');
    await Db.set('loop', '${ap.loopMode.index}');
    await Db.set('speed', '${ap.speed}');
    await Db.set('volume', '$userVolume');
  }

  Future<void> _restore() async {
    final ids = (await Db.get('queue') ?? '')
        .split(',')
        .map(int.tryParse)
        .whereType<int>()
        .toList();
    if (ids.isEmpty) return;
    final rows = await Db.songs(where: 'id IN (${ids.map((_) => '?').join(',')})', args: ids);
    final by = {for (final s in rows) s.id: s};
    queue = [for (final i in ids) if (by[i] != null) by[i]!];
    if (queue.isEmpty) return;
    final idx = (int.tryParse(await Db.get('index') ?? '') ?? 0).clamp(0, queue.length - 1);
    final pos = max(0, int.tryParse(await Db.get('pos') ?? '') ?? 0);
    cs = ConcatenatingAudioSource(children: queue.map(_src).toList());
    try {
      await ap.setAudioSource(cs!, initialIndex: idx, initialPosition: Duration(milliseconds: pos));
      _counted = idx;
      _applyEq();
      await ap.setShuffleModeEnabled(await Db.get('shuffle') == '1');
      final loopIdx = (int.tryParse(await Db.get('loop') ?? '') ?? 0).clamp(0, LoopMode.values.length - 1);
      await ap.setLoopMode(LoopMode.values[loopIdx]);
      final spd = (double.tryParse(await Db.get('speed') ?? '') ?? 1.0).clamp(0.25, 3.0);
      await ap.setSpeed(spd);
      await ap.setVolume(userVolume);
    } catch (_) {
      queue = [];
      cs = null;
    }
  }
}
