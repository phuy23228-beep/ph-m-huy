import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'backup.dart';
import 'eq.dart';
import 'stats.dart';
import 'db.dart';
import 'importer.dart';
import 'player.dart';

final themeMode = ValueNotifier(ThemeMode.dark);
const purple = Color(0xFF8B5CF6);
const grad = LinearGradient(colors: [Color(0xFF6D28D9), Color(0xFFC084FC)]);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) {
    await JustAudioBackground.init(
      androidNotificationChannelId: 'com.mymusic.audio',
      androidNotificationChannelName: 'My Music',
      androidNotificationOngoing: true,
    );
  }
  await Db.init();
  final pl = Player();
  await pl.init();
  themeMode.value = (await Db.get('theme')) == 'light' ? ThemeMode.light : ThemeMode.dark;
  runApp(MultiProvider(
    providers: [ChangeNotifierProvider.value(value: pl), ChangeNotifierProvider(create: (_) => Lib())],
    child: const App(),
  ));
}

ThemeData _theme(Brightness b) => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: purple, brightness: b),
      scaffoldBackgroundColor: b == Brightness.dark ? const Color(0xFF0B0B10) : null,
    );

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
        valueListenable: themeMode,
        builder: (_, m, __) => MaterialApp(
          title: 'My Music',
          debugShowCheckedModeBanner: false,
          theme: _theme(Brightness.light),
          darkTheme: _theme(Brightness.dark),
          themeMode: m,
          home: const Shell(),
        ),
      );
}

// ---------- Helpers ----------
Widget art(Song? s, double size) {
  Widget ph() => Container(
        width: size, height: size,
        decoration: const BoxDecoration(gradient: grad),
        child: Icon(Icons.music_note, color: Colors.white, size: size * .5),
      );
  return ClipRRect(
    borderRadius: BorderRadius.circular(size > 80 ? 20 : 10),
    child: s?.cover != null
        ? Image.file(File(s!.cover!), width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, __, ___) => ph())
        : ph(),
  );
}

String fmt(int ms) {
  final d = Duration(milliseconds: ms);
  return '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

String mb(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MB';

void toast(BuildContext c, String m) => ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

Future<void> doImport(BuildContext c) async {
  final lib = c.read<Lib>();
  final files = await Importer.pick();
  if (files == null || files.isEmpty || !c.mounted) return;
  final nav = Navigator.of(c, rootNavigator: true);
  showDialog(
    context: c,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      title: const Text('Đang nhập nhạc...'),
      content: ValueListenableBuilder<double>(
        valueListenable: Importer.progress,
        builder: (_, v, __) => LinearProgressIndicator(value: v),
      ),
    ),
  );
  String msg;
  try {
    msg = await Importer.run(files);
  } catch (e) {
    msg = 'Lỗi: $e';
  } finally {
    if (nav.mounted) nav.pop();
  }
  lib.bump();
  if (c.mounted) {
    toast(c, msg);
  }
}

Future<void> songAction(BuildContext c, Song s, String a) async {
  final lib = c.read<Lib>(), pl = c.read<Player>();
  switch (a) {
    case 'fav':
      await Db.d.update('songs', {'fav': s.fav ? 0 : 1}, where: 'id=?', whereArgs: [s.id]);
      await pl.refreshSong(s.id);
      lib.bump();
    case 'queue':
      await pl.enqueue(s);
      if (c.mounted) toast(c, 'Đã thêm vào hàng chờ');
    case 'pl':
      await addToPlaylist(c, [s.id]);
    case 'edit':
      await editSong(c, s);
    case 'del':
      await deleteSongs(c, [s.id]);
  }
}

Future<bool> deleteSongs(BuildContext c, List<int> ids) async {
  if (ids.isEmpty) return false;
  final lib = c.read<Lib>(), pl = c.read<Player>();
  final ok = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: const Text('Xóa khỏi thư viện?'),
      content: Text('${ids.length} bài sẽ bị xóa vĩnh viễn khỏi ứng dụng.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Xóa')),
      ],
    ),
  );
  if (ok != true) return false;
  await pl.removeSongsByIds(ids.toSet());
  final songs = await Db.songs(where: 'id IN (${ids.map((_) => '?').join(',')})', args: ids);
  for (final s in songs) {
    try { await File(s.file).delete(); } catch (_) {}
    if (s.cover != null) { try { await File(s.cover!).delete(); } catch (_) {} }
  }
  for (final id in ids) {
    await Db.d.delete('songs', where: 'id=?', whereArgs: [id]);
    await Db.d.delete('playlist_songs', where: 'song_id=?', whereArgs: [id]);
    await Db.d.delete('history', where: 'song_id=?', whereArgs: [id]);
  }
  lib.bump();
  return true;
}

Future<String?> askText(BuildContext c, String title, [String initial = '']) async {
  final t = TextEditingController(text: initial);
  try {
    return await showDialog<String>(
      context: c,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: t, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          FilledButton(onPressed: () => Navigator.pop(ctx, t.text.trim()), child: const Text('Lưu')),
        ],
      ),
    );
  } finally {
    t.dispose();
  }
}

Future<bool> addToPlaylist(BuildContext c, List<int> ids) async {
  if (ids.isEmpty) return false;
  final lib = c.read<Lib>();
  final pls = await Db.d.query('playlists');
  if (!c.mounted) return false;
  final pick = await showModalBottomSheet<int>(
    context: c,
    builder: (ctx) => ListView(children: [
      ListTile(leading: const Icon(Icons.add), title: const Text('Playlist mới'), onTap: () => Navigator.pop(ctx, -1)),
      for (final r in pls)
        ListTile(
          leading: const Icon(Icons.queue_music),
          title: Text(r['name'] as String),
          onTap: () => Navigator.pop(ctx, r['id'] as int),
        ),
    ]),
  );
  if (pick == null || !c.mounted) return false;
  var pid = pick;
  if (pid == -1) {
    final n = await askText(c, 'Tên playlist');
    if (n == null || n.isEmpty) return false;
    pid = await Db.d.insert('playlists', {'name': n});
  }
  final m = await Db.d.rawQuery('SELECT COALESCE(MAX(pos),-1) m FROM playlist_songs WHERE playlist_id=?', [pid]);
  var pos = (m.first['m'] as int) + 1;
  for (final id in ids) {
    await Db.d.insert('playlist_songs', {'playlist_id': pid, 'song_id': id, 'pos': pos++},
        conflictAlgorithm: ConflictAlgorithm.ignore);
  }
  lib.bump();
  if (c.mounted) toast(c, 'Đã thêm vào playlist');
  return true;
}

Future<void> editSong(BuildContext c, Song s) async {
  final title = TextEditingController(text: s.title), artist = TextEditingController(text: s.artist);
  String? pickedCoverPath;
  final lib = c.read<Lib>(), pl = c.read<Player>();
  try {
    await showDialog(
      context: c,
      builder: (_) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Sửa thông tin'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: title, decoration: const InputDecoration(labelText: 'Tên bài hát')),
            TextField(controller: artist, decoration: const InputDecoration(labelText: 'Nghệ sĩ')),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.image),
              label: Text(pickedCoverPath == null ? 'Đổi ảnh bìa' : 'Đã chọn ảnh mới'),
              onPressed: () async {
                final r = await FilePicker.platform.pickFiles(type: FileType.image);
                final path = r?.files.single.path;
                if (path != null) {
                  set(() => pickedCoverPath = path);
                }
              },
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
            FilledButton(
              onPressed: () async {
                String? newCover;
                if (pickedCoverPath != null) {
                  final name = 'c${DateTime.now().millisecondsSinceEpoch}${p.extension(pickedCoverPath!)}';
                  await File(pickedCoverPath!).copy(p.join(Db.root, 'covers', name));
                  newCover = name;
                  if (s.cover != null) {
                    try { await File(s.cover!).delete(); } catch (_) {}
                  }
                }
                await Db.d.update('songs', {
                  'title': title.text.trim().isEmpty ? s.title : title.text.trim(),
                  'artist': artist.text.trim().isEmpty ? s.artist : artist.text.trim(),
                  if (newCover != null) 'cover': newCover,
                }, where: 'id=?', whereArgs: [s.id]);
                await pl.refreshSong(s.id);
                lib.bump();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Lưu'),
            ),
          ],
        ),
      ),
    );
  } finally {
    title.dispose();
    artist.dispose();
  }
}

// ---------- Shell ----------
class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int tab = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused || s == AppLifecycleState.detached) context.read<Player>().save();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: IndexedStack(index: tab, children: const [
            HomePage(), SongsPage(search: true), SongsPage(search: false), PlaylistsPage(), SettingsPage(),
          ]),
        ),
        bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
          const MiniPlayer(),
          NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Trang chủ'),
              NavigationDestination(icon: Icon(Icons.search), label: 'Tìm kiếm'),
              NavigationDestination(icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music), label: 'Thư viện'),
              NavigationDestination(icon: Icon(Icons.queue_music), label: 'Playlist'),
              NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Cài đặt'),
            ],
          ),
        ]),
      );
}

// ---------- Mini player & Now playing ----------
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});
  @override
  Widget build(BuildContext context) => Consumer<Player>(builder: (c, pl, _) {
        final s = pl.current;
        if (s == null) return const SizedBox.shrink();
        return GestureDetector(
          onTap: () => Navigator.push(c, MaterialPageRoute(fullscreenDialog: true, builder: (_) => const NowPlaying())),
          child: Container(
            margin: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(gradient: grad, borderRadius: BorderRadius.circular(16)),
            child: Row(children: [
              art(s, 44),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ])),
              Wave(on: pl.ap.playing),
              IconButton(
                color: Colors.white,
                icon: Icon(pl.ap.playing ? Icons.pause : Icons.play_arrow),
                onPressed: () => pl.ap.playing ? pl.ap.pause() : pl.ap.play(),
              ),
              IconButton(color: Colors.white, icon: const Icon(Icons.skip_next), onPressed: pl.ap.hasNext ? pl.ap.seekToNext : null),
            ]),
          ),
        );
      });
}

class Wave extends StatefulWidget {
  final bool on;
  const Wave({super.key, required this.on});
  @override
  State<Wave> createState() => _WaveState();
}

class _WaveState extends State<Wave> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(seconds: 1));

  @override
  void initState() {
    super.initState();
    if (widget.on) c.repeat();
  }

  @override
  void didUpdateWidget(Wave oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.on && !c.isAnimating) {
      c.repeat();
    } else if (!widget.on && c.isAnimating) {
      c.stop();
    }
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: c,
        builder: (_, __) => Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
          for (var i = 0; i < 4; i++)
            Container(
              width: 3, margin: const EdgeInsets.symmetric(horizontal: 1),
              height: widget.on ? 6 + 14 * sin(c.value * 2 * pi + i * 1.3).abs() : 4,
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2)),
            ),
        ]),
      );
}

class NowPlaying extends StatelessWidget {
  const NowPlaying({super.key});
  @override
  Widget build(BuildContext context) => Consumer<Player>(builder: (c, pl, _) {
        final s = pl.current;
        final ap = pl.ap;
        if (s == null) return const Scaffold(body: Center(child: Text('Chưa có bài hát')));
        return Scaffold(
          appBar: AppBar(
            leading: IconButton(icon: const Icon(Icons.keyboard_arrow_down), onPressed: () => Navigator.pop(c)),
            title: const Text('Đang phát'),
            actions: [IconButton(icon: const Icon(Icons.queue_music), onPressed: () => showQueue(c))],
          ),
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(children: [
              Expanded(child: Center(child: LayoutBuilder(builder: (_, k) => art(s, min(k.maxWidth, k.maxHeight))))),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(c).textTheme.titleLarge),
                  Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                ])),
                IconButton(
                  icon: Icon(s.fav ? Icons.favorite : Icons.favorite_border),
                  onPressed: () => songAction(c, s, 'fav'),
                ),
              ]),
              StreamBuilder<Duration>(
                stream: ap.positionStream,
                builder: (_, snap) {
                  final pos = snap.data ?? Duration.zero;
                  final total = (ap.duration ?? Duration(milliseconds: s.duration)).inMilliseconds.toDouble().clamp(1.0, double.infinity);
                  return Column(children: [
                    Slider(
                      value: pos.inMilliseconds.toDouble().clamp(0.0, total),
                      max: total,
                      onChanged: (v) => ap.seek(Duration(milliseconds: v.toInt())),
                    ),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(fmt(pos.inMilliseconds)), Text(fmt(total.toInt()))]),
                  ]);
                },
              ),
              Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                IconButton(icon: Icon(Icons.shuffle, color: ap.shuffleModeEnabled ? purple : null), onPressed: pl.toggleShuffle),
                IconButton(iconSize: 36, icon: const Icon(Icons.skip_previous), onPressed: ap.hasPrevious ? ap.seekToPrevious : null),
                IconButton.filled(
                  iconSize: 44,
                  icon: Icon(ap.playing ? Icons.pause : Icons.play_arrow),
                  onPressed: () => ap.playing ? ap.pause() : ap.play(),
                ),
                IconButton(iconSize: 36, icon: const Icon(Icons.skip_next), onPressed: ap.hasNext ? ap.seekToNext : null),
                IconButton(
                  icon: Icon(ap.loopMode == LoopMode.one ? Icons.repeat_one : Icons.repeat, color: ap.loopMode == LoopMode.off ? null : purple),
                  onPressed: pl.cycleLoop,
                ),
              ]),
              Row(children: [
                const Icon(Icons.volume_down),
                Expanded(child: Slider(value: pl.userVolume.clamp(0.0, 1.0), onChanged: pl.setUserVolume)),
                const Icon(Icons.volume_up),
              ]),
            ]),
          ),
        );
      });

  void showQueue(BuildContext c) => showModalBottomSheet(
        context: c,
        isScrollControlled: true,
        builder: (_) => Consumer<Player>(
          builder: (c, pl, _) => SizedBox(
            height: MediaQuery.of(c).size.height * .6,
            child: ListView.builder(
              itemCount: pl.queue.length,
              itemBuilder: (_, i) => ListTile(
                leading: art(pl.queue[i], 40),
                title: Text(pl.queue[i].title, maxLines: 1),
                selected: i == pl.ap.currentIndex,
                subtitle: Text(pl.queue[i].artist, maxLines: 1),
                onTap: () => pl.ap.seek(Duration.zero, index: i),
                trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => pl.removeAt(i)),
              ),
            ),
          ),
        ),
      );
}

// ---------- Song widgets ----------
class SongTile extends StatelessWidget {
  final Song s;
  final VoidCallback onTap;
  final VoidCallback? onLong;
  final bool selected;
  const SongTile({super.key, required this.s, required this.onTap, this.onLong, this.selected = false});
  @override
  Widget build(BuildContext context) {
    final playing = context.select<Player, bool>((p) => p.current?.id == s.id);
    return ListTile(
      selected: selected,
      selectedTileColor: purple.withOpacity(.2),
      leading: art(s, 48),
      title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: playing ? purple : null, fontWeight: playing ? FontWeight.bold : null)),
      subtitle: Text('${s.artist} • ${fmt(s.duration)}', maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: onTap,
      onLongPress: onLong,
      trailing: PopupMenuButton<String>(
        onSelected: (a) => songAction(context, s, a),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'fav', child: Text(s.fav ? 'Bỏ yêu thích' : 'Yêu thích')),
          const PopupMenuItem(value: 'queue', child: Text('Thêm vào hàng chờ')),
          const PopupMenuItem(value: 'pl', child: Text('Thêm vào playlist')),
          const PopupMenuItem(value: 'edit', child: Text('Sửa thông tin')),
          const PopupMenuItem(value: 'del', child: Text('Xóa khỏi thư viện')),
        ],
      ),
    );
  }
}

class SongsPage extends StatefulWidget {
  final bool search;
  const SongsPage({super.key, required this.search});
  @override
  State<SongsPage> createState() => _SongsPageState();
}

class _SongsPageState extends State<SongsPage> {
  final _searchCtrl = TextEditingController();
  String q = '', sort = 'added DESC';
  final sel = <int>{};
  static const sorts = {
    'Ngày thêm': 'added DESC',
    'Tên': 'title COLLATE NOCASE ASC',
    'Thời lượng': 'duration DESC',
    'Lượt nghe': 'plays DESC',
  };

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<Lib>();
    final pl = context.read<Player>();
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([
        Db.songs(
          where: q.isEmpty ? null : 'title LIKE ? OR artist LIKE ? OR album LIKE ?',
          args: q.isEmpty ? null : ['%$q%', '%$q%', '%$q%'],
          order: sort,
        ),
        Db.d.rawQuery('SELECT COUNT(*) c, COALESCE(SUM(size),0) s FROM songs'),
      ]),
      builder: (c, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final songs = snap.data![0] as List<Song>;
        final st = (snap.data![1] as List).first as Map;
        return Column(children: [
          if (sel.isNotEmpty)
            Row(children: [
              IconButton(icon: const Icon(Icons.close), onPressed: () => setState(sel.clear)),
              Text('${sel.length} đã chọn'),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.playlist_add),
                onPressed: () async {
                  final ok = await addToPlaylist(c, sel.toList());
                  if (ok && mounted) setState(sel.clear);
                },
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  final ok = await deleteSongs(c, sel.toList());
                  if (ok && mounted) setState(sel.clear);
                },
              ),
            ])
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      hintText: 'Tìm bài hát, nghệ sĩ, album',
                      prefixIcon: const Icon(Icons.search),
                      filled: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                    ),
                    onChanged: (v) => setState(() => q = v.trim()),
                  ),
                ),
                if (!widget.search)
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.sort),
                    onSelected: (v) => setState(() => sort = v),
                    itemBuilder: (_) => [for (final e in sorts.entries) PopupMenuItem(value: e.value, child: Text(e.key))],
                  ),
              ]),
            ),
          if (!widget.search)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(alignment: Alignment.centerLeft, child: Text('${st['c']} bài • ${mb(st['s'] as int)}', style: Theme.of(c).textTheme.bodySmall)),
            ),
          Expanded(
            child: songs.isEmpty
                ? const Center(child: Text('Không có bài hát'))
                : ListView.builder(
                    itemCount: songs.length,
                    itemBuilder: (_, i) {
                      final s = songs[i];
                      return SongTile(
                        s: s,
                        selected: sel.contains(s.id),
                        onLong: () => setState(() => sel.add(s.id)),
                        onTap: () => sel.isNotEmpty
                            ? setState(() => sel.contains(s.id) ? sel.remove(s.id) : sel.add(s.id))
                            : pl.play(songs, i),
                      );
                    },
                  ),
          ),
        ]);
      },
    );
  }
}

// ---------- Home ----------
class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context) {
    context.watch<Lib>();
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([
        Db.songs(where: 'last_played>0', order: 'last_played DESC', limit: 15),
        Db.songs(where: 'fav=1', limit: 15),
        Db.songs(limit: 15),
        Db.songs(where: 'plays>0', order: 'plays DESC', limit: 15),
        Db.d.query('playlists'),
      ]),
      builder: (c, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final d = snap.data!;
        final pls = d[4] as List<Map<String, Object?>>;
        return ListView(padding: const EdgeInsets.only(bottom: 16), children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(child: Text('My Music', style: Theme.of(c).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold))),
              FilledButton.icon(onPressed: () => doImport(c), icon: const Icon(Icons.upload_file), label: const Text('Tải nhạc lên')),
            ]),
          ),
          _section(c, 'Nghe gần đây', d[0]),
          _section(c, 'Bài hát yêu thích', d[1]),
          if (pls.isNotEmpty) ...[
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text('Playlist cá nhân', style: Theme.of(c).textTheme.titleMedium)),
            SizedBox(
              height: 48,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                for (final r in pls)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ActionChip(
                      label: Text(r['name'] as String),
                      onPressed: () => Navigator.push(c, MaterialPageRoute(builder: (_) => PlaylistDetail(id: r['id'] as int, name: r['name'] as String))),
                    ),
                  ),
              ]),
            ),
          ],
          _section(c, 'Mới tải lên', d[2]),
          _section(c, 'Nghe nhiều nhất', d[3]),
        ]);
      },
    );
  }

  Widget _section(BuildContext c, String title, List<Song> list) {
    if (list.isEmpty) return const SizedBox.shrink();
    final pl = c.read<Player>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), child: Text(title, style: Theme.of(c).textTheme.titleMedium)),
      SizedBox(
        height: 170,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: list.length,
          itemBuilder: (_, i) => GestureDetector(
            onTap: () => pl.play(list, i),
            child: Container(
              width: 120,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                art(list[i], 120),
                const SizedBox(height: 6),
                Text(list[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(list[i].artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}

// ---------- Playlists ----------
class PlaylistsPage extends StatelessWidget {
  const PlaylistsPage({super.key});
  @override
  Widget build(BuildContext context) {
    context.watch<Lib>();
    final lib = context.read<Lib>();
    return FutureBuilder<List<Map<String, Object?>>>(
      future: Db.d.rawQuery('SELECT p.*, (SELECT COUNT(*) FROM playlist_songs WHERE playlist_id=p.id) n FROM playlists p'),
      builder: (c, snap) {
        final pls = snap.data ?? [];
        return Scaffold(
          backgroundColor: Colors.transparent,
          floatingActionButton: FloatingActionButton(
            onPressed: () async {
              final n = await askText(c, 'Tên playlist');
              if (n != null && n.isNotEmpty) {
                await Db.d.insert('playlists', {'name': n});
                lib.bump();
              }
            },
            child: const Icon(Icons.add),
          ),
          body: ListView(children: [
            _auto(c, Icons.favorite, 'Bài hát yêu thích', () => Db.songs(where: 'fav=1')),
            _auto(c, Icons.history, 'Nghe gần đây', () => Db.songs(where: 'last_played>0', order: 'last_played DESC', limit: 50)),
            _auto(c, Icons.trending_up, 'Nghe nhiều nhất', () => Db.songs(where: 'plays>0', order: 'plays DESC', limit: 50)),
            const Divider(),
            for (final r in pls)
              ListTile(
                leading: const Icon(Icons.queue_music),
                title: Text(r['name'] as String),
                subtitle: Text('${r['n']} bài'),
                onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => PlaylistDetail(id: r['id'] as int, name: r['name'] as String))),
                trailing: PopupMenuButton<String>(
                  onSelected: (a) async {
                    if (a == 'rename') {
                      final n = await askText(c, 'Đổi tên', r['name'] as String);
                      if (n != null && n.isNotEmpty) await Db.d.update('playlists', {'name': n}, where: 'id=?', whereArgs: [r['id']]);
                    } else {
                      await Db.d.delete('playlists', where: 'id=?', whereArgs: [r['id']]);
                      await Db.d.delete('playlist_songs', where: 'playlist_id=?', whereArgs: [r['id']]);
                    }
                    lib.bump();
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('Đổi tên')),
                    PopupMenuItem(value: 'del', child: Text('Xóa playlist')),
                  ],
                ),
              ),
          ]),
        );
      },
    );
  }

  Widget _auto(BuildContext c, IconData i, String t, Future<List<Song>> Function() f) => ListTile(
        leading: CircleAvatar(backgroundColor: purple, child: Icon(i, color: Colors.white)),
        title: Text(t),
        onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => AutoList(title: t, load: f))),
      );
}

class AutoList extends StatelessWidget {
  final String title;
  final Future<List<Song>> Function() load;
  const AutoList({super.key, required this.title, required this.load});
  @override
  Widget build(BuildContext context) {
    context.watch<Lib>();
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: FutureBuilder<List<Song>>(
        future: load(),
        builder: (c, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final songs = snap.data!;
          if (songs.isEmpty) return const Center(child: Text('Không có bài hát'));
          return ListView.builder(
            itemCount: songs.length,
            itemBuilder: (c, i) => SongTile(s: songs[i], onTap: () => c.read<Player>().play(songs, i)),
          );
        },
      ),
    );
  }
}

class PlaylistDetail extends StatefulWidget {
  final int id;
  final String name;
  const PlaylistDetail({super.key, required this.id, required this.name});
  @override
  State<PlaylistDetail> createState() => _PlaylistDetailState();
}

class _PlaylistDetailState extends State<PlaylistDetail> {
  List<Song>? songs;
  Lib? _lib;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lib = context.read<Lib>();
    if (_lib != lib) {
      _lib?.removeListener(load);
      _lib = lib..addListener(load);
      load();
    }
  }

  @override
  void dispose() {
    _lib?.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    final r = await Db.d.rawQuery(
        'SELECT s.* FROM songs s JOIN playlist_songs ps ON ps.song_id=s.id WHERE ps.playlist_id=? ORDER BY ps.pos', [widget.id]);
    if (mounted) setState(() => songs = r.map(Song.new).toList());
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.read<Player>();
    final l = songs;
    return Scaffold(
      appBar: AppBar(title: Text(widget.name), actions: [
        IconButton(icon: const Icon(Icons.shuffle), onPressed: l == null || l.isEmpty ? null : () async {
          await pl.ap.setShuffleModeEnabled(true);
          pl.play(l, Random().nextInt(l.length));
        }),
        IconButton(icon: const Icon(Icons.play_arrow), onPressed: l == null || l.isEmpty ? null : () => pl.play(l, 0)),
      ]),
      body: l == null
          ? const Center(child: CircularProgressIndicator())
          : l.isEmpty
              ? const Center(child: Text('Playlist trống'))
              : ReorderableListView.builder(
              itemCount: l.length,
              onReorder: (a, b) async {
                if (b > a) b--;
                setState(() => l.insert(b, l.removeAt(a)));
                await Db.d.transaction((t) async {
                  for (var i = 0; i < l.length; i++) {
                    await t.update('playlist_songs', {'pos': i}, where: 'playlist_id=? AND song_id=?', whereArgs: [widget.id, l[i].id]);
                  }
                });
              },
              itemBuilder: (c, i) => Dismissible(
                key: ValueKey(l[i].id),
                direction: DismissDirection.endToStart,
                background: Container(color: Colors.red, alignment: Alignment.centerRight, padding: const EdgeInsets.only(right: 16), child: const Icon(Icons.remove_circle, color: Colors.white)),
                onDismissed: (_) async {
                  final removed = l.removeAt(i);
                  setState(() {});
                  await Db.d.delete('playlist_songs', where: 'playlist_id=? AND song_id=?', whereArgs: [widget.id, removed.id]);
                  if (mounted) context.read<Lib>().bump();
                },
                child: SongTile(s: l[i], onTap: () => pl.play(l, i)),
              ),
            ),
    );
  }
}

// ---------- Settings ----------
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) {
    context.watch<Lib>();
    return FutureBuilder<List<Map<String, Object?>>>(
      future: Db.d.rawQuery('SELECT COUNT(*) c, COALESCE(SUM(size),0) s FROM songs'),
      builder: (c, snap) {
        final st = snap.data?.first;
        return Consumer<Player>(builder: (c, pl, _) => ListView(children: [
              const Padding(padding: EdgeInsets.all(16), child: Text('Cài đặt', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold))),
              ValueListenableBuilder<ThemeMode>(
                valueListenable: themeMode,
                builder: (_, m, __) => SwitchListTile(
                  title: const Text('Chế độ tối'),
                  value: m == ThemeMode.dark,
                  onChanged: (v) {
                    themeMode.value = v ? ThemeMode.dark : ThemeMode.light;
                    Db.set('theme', v ? 'dark' : 'light');
                  },
                ),
              ),
              ListTile(
                title: const Text('Tốc độ phát'),
                subtitle: Wrap(spacing: 8, children: [
                  for (final v in [0.75, 1.0, 1.25, 1.5, 2.0])
                    ChoiceChip(label: Text('${v}x'), selected: pl.ap.speed == v, onSelected: (_) => pl.ap.setSpeed(v)),
                ]),
              ),
              ListTile(
                title: const Text('Hẹn giờ tắt nhạc'),
                subtitle: Wrap(spacing: 8, children: [
                  ChoiceChip(label: const Text('Tắt'), selected: pl.sleepAt == null, onSelected: (_) => pl.setSleep(null)),
                  for (final m in [15, 30, 60])
                    ChoiceChip(
                      label: Text('$m phút'),
                      selected: pl.sleepAt != null && pl.sleepMinutes == m,
                      onSelected: (_) {
                        pl.setSleep(Duration(minutes: m));
                        toast(c, 'Nhạc sẽ tắt sau $m phút');
                      },
                    ),
                ]),
              ),
              ListTile(
                title: const Text('Chuyển bài mờ dần'),
                subtitle: Wrap(spacing: 8, children: [
                  for (final s in [0, 2, 4, 6, 8, 12])
                    ChoiceChip(label: Text(s == 0 ? 'Tắt' : '${s}s'), selected: pl.xfade == s, onSelected: (_) => pl.setXfade(s)),
                ]),
              ),
              ListTile(leading: const Icon(Icons.equalizer), title: const Text('Equalizer'), onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => const EqPage()))),
              ListTile(
                leading: const Icon(Icons.storage),
                title: Text('${st?['c'] ?? 0} bài hát'),
                subtitle: Text('Dung lượng đã dùng: ${mb((st?['s'] as int?) ?? 0)}'),
              ),
              ListTile(leading: const Icon(Icons.upload_file), title: const Text('Tải nhạc lên'), onTap: () => doImport(c)),
              const Divider(),
              ListTile(leading: const Icon(Icons.bar_chart), title: const Text('Thống kê nghe nhạc'), onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => const StatsPage()))),
              ListTile(leading: const Icon(Icons.backup), title: const Text('Sao lưu thư viện'), subtitle: const Text('Nhạc, playlist, lịch sử, thống kê và cài đặt'), onTap: () => doBackup(c)),
              ListTile(leading: const Icon(Icons.restore), title: const Text('Khôi phục thư viện'), onTap: () => doRestore(c)),
              ListTile(leading: const Icon(Icons.ios_share), title: const Text('Xuất playlist'), onTap: () => doExportPlaylists(c)),
              ListTile(leading: const Icon(Icons.file_download), title: const Text('Nhập playlist'), onTap: () => doImportPlaylists(c)),
            ]));
      },
    );
  }
}

// ---------- Sao lưu / khôi phục ----------
Future<String> busy(BuildContext c, String msg, Future<String> Function() job) async {
  final lib = c.read<Lib>();
  final nav = Navigator.of(c, rootNavigator: true);
  showDialog(
    context: c,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(content: Row(children: [const CircularProgressIndicator(), const SizedBox(width: 16), Expanded(child: Text(msg))])),
    ),
  );
  String r;
  try {
    r = await job();
  } catch (e) {
    r = 'Lỗi: $e';
  } finally {
    if (nav.mounted) nav.pop();
  }
  lib.bump();
  if (c.mounted) {
    toast(c, r);
  }
  return r;
}

Rect? _shareOrigin(BuildContext c) {
  final box = c.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize || box.size.isEmpty) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

Future<void> doBackup(BuildContext c) async {
  final origin = _shareOrigin(c);
  String? path;
  await busy(c, 'Đang tạo bản sao lưu...', () async {
    path = await Backup.create();
    return 'Đã tạo bản sao lưu';
  });
  if (path != null && c.mounted) {
    await Share.shareXFiles([XFile(path!)], text: 'Sao lưu My Music', sharePositionOrigin: origin);
  }
}

Future<void> doRestore(BuildContext c) async {
  final ok = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: const Text('Khôi phục thư viện?'),
      content: const Text('Toàn bộ thư viện hiện tại sẽ được thay thế bằng bản sao lưu.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tiếp tục')),
      ],
    ),
  );
  if (ok != true) return;
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
  final path = r?.files.single.path;
  if (path == null || !c.mounted) return;
  final pl = c.read<Player>();
  await pl.clear();
  if (!c.mounted) return;
  await busy(c, 'Đang khôi phục...', () => Backup.restore(path));
  await pl.reloadSettings();
  themeMode.value = (await Db.get('theme')) == 'light' ? ThemeMode.light : ThemeMode.dark;
}

Future<void> doExportPlaylists(BuildContext c) async {
  final origin = _shareOrigin(c);
  String? path;
  await busy(c, 'Đang xuất playlist...', () async {
    path = await Backup.exportPlaylists();
    return 'Đã xuất playlist';
  });
  if (path != null && c.mounted) {
    await Share.shareXFiles([XFile(path!)], sharePositionOrigin: origin);
  }
}

Future<void> doImportPlaylists(BuildContext c) async {
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
  final path = r?.files.single.path;
  if (path == null || !c.mounted) return;
  await busy(c, 'Đang nhập playlist...', () => Backup.importPlaylists(path));
}
