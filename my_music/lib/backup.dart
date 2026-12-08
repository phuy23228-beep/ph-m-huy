import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'db.dart';

const _tables = ['songs', 'playlists', 'playlist_songs', 'history', 'settings', 'daily_stats'];

class Backup {
  /// Tạo file .zip gồm backup.json (toàn bộ bảng) + thư mục music/ + covers/. Trả về đường dẫn file.
  static Future<String> create() async {
    final data = <String, Object?>{'app': 'my_music', 'version': 1, 'created': DateTime.now().toIso8601String()};
    for (final t in _tables) {
      data[t] = await Db.d.query(t);
    }
    final tmp = (await getTemporaryDirectory()).path;
    final n = DateTime.now();
    final stamp = '${dayKey(n).replaceAll('-', '')}_${n.hour.toString().padLeft(2, '0')}${n.minute.toString().padLeft(2, '0')}';
    final out = p.join(tmp, 'my_music_backup_$stamp.zip');
    final jf = File(p.join(tmp, 'backup.json'));
    await jf.writeAsString(jsonEncode(data));
    final enc = ZipFileEncoder();
    enc.create(out);
    try {
      await enc.addFile(jf, 'backup.json');
      for (final dir in ['music', 'covers']) {
        final d = Directory(p.join(Db.root, dir));
        if (!await d.exists()) continue;
        await for (final e in d.list()) {
          if (e is File) {
            await enc.addFile(e, '$dir/${p.basename(e.path)}', dir == 'music' ? ZipFileEncoder.STORE : ZipFileEncoder.GZIP);
          }
        }
      }
    } finally {
      enc.close();
      await jf.delete();
    }
    return out;
  }

  /// Thay toàn bộ thư viện hiện tại bằng nội dung bản sao lưu.
  static Future<String> restore(String zipPath) async {
    final stage = Directory(p.join(Db.root, 'restore_tmp'));
    if (await stage.exists()) await stage.delete(recursive: true);
    await stage.create();
    var swapped = false;
    try {
      await extractFileToDisk(zipPath, stage.path);
      final jf = File(p.join(stage.path, 'backup.json'));
      if (!await jf.exists()) throw 'Tệp sao lưu không hợp lệ';
      final data = jsonDecode(await jf.readAsString()) as Map<String, dynamic>;
      if (data['app'] != 'my_music') throw 'Tệp sao lưu không hợp lệ';

      final songs = ((data['songs'] as List?) ?? []).cast<Map>();
      final ids = <int>{
        for (final s in songs)
          if (s['id'] is int &&
              s['file'] is String &&
              File(p.join(stage.path, 'music', p.basename(s['file'] as String))).existsSync())
            s['id'] as int
      };
      final missing = songs.length - ids.length;

      await _swap('music', stage);
      await _swap('covers', stage);
      swapped = true;

      await Db.d.transaction((t) async {
        for (final tb in _tables) {
          await t.delete(tb);
        }
        final b = t.batch();
        for (final tb in _tables) {
          for (final raw in ((data[tb] as List?) ?? [])) {
            final row = Map<String, Object?>.from(raw as Map);
            if (tb == 'songs' && !ids.contains(row['id'])) continue;
            if ((tb == 'playlist_songs' || tb == 'history') && !ids.contains(row['song_id'])) continue;
            if (tb == 'settings' && const ['queue', 'index', 'pos'].contains(row['k'])) continue;
            b.insert(tb, row);
          }
        }
        await b.commit(noResult: true);
      });

      for (final n in ['music', 'covers']) {
        final old = Directory(p.join(Db.root, '${n}_old'));
        if (await old.exists()) await old.delete(recursive: true);
      }
      return 'Đã khôi phục ${ids.length} bài hát${missing > 0 ? ' • thiếu $missing file' : ''}';
    } catch (e) {
      if (swapped || await Directory(p.join(Db.root, 'music_old')).exists()) await _rollback();
      rethrow;
    } finally {
      if (await stage.exists()) await stage.delete(recursive: true);
    }
  }

  static Future<void> _swap(String name, Directory stage) async {
    final live = Directory(p.join(Db.root, name)), old = Directory(p.join(Db.root, '${name}_old'));
    if (await old.exists()) await old.delete(recursive: true);
    if (await live.exists()) await live.rename(old.path);
    final nw = Directory(p.join(stage.path, name));
    if (await nw.exists()) {
      await nw.rename(live.path);
    } else {
      await live.create();
    }
  }

  static Future<void> _rollback() async {
    for (final n in ['music', 'covers']) {
      final live = Directory(p.join(Db.root, n)), old = Directory(p.join(Db.root, '${n}_old'));
      if (await old.exists()) {
        if (await live.exists()) await live.delete(recursive: true);
        await old.rename(live.path);
      }
    }
  }

  /// Xuất playlist ra JSON, nhận diện bài hát bằng mã băm nên nhập lại được trên thiết bị khác.
  static Future<String> exportPlaylists() async {
    final out = [];
    for (final r in await Db.d.query('playlists')) {
      final rows = await Db.d.rawQuery(
          'SELECT s.hash, s.title, s.artist FROM songs s JOIN playlist_songs ps ON ps.song_id=s.id WHERE ps.playlist_id=? ORDER BY ps.pos',
          [r['id']]);
      out.add({'name': r['name'], 'songs': rows});
    }
    final f = File(p.join((await getTemporaryDirectory()).path, 'my_music_playlists.json'));
    await f.writeAsString(jsonEncode({'app': 'my_music', 'version': 1, 'playlists': out}));
    return f.path;
  }

  static Future<String> importPlaylists(String path) async {
    final data = jsonDecode(await File(path).readAsString()) as Map<String, dynamic>;
    if (data['app'] != 'my_music') throw 'Tệp playlist không hợp lệ';
    int made = 0, added = 0, miss = 0;
    for (final pl in ((data['playlists'] as List?) ?? []).cast<Map>()) {
      final name = (pl['name'] as String?)?.trim();
      if (name == null || name.isEmpty) continue;
      final pid = await Db.d.insert('playlists', {'name': name});
      made++;
      var pos = 0;
      for (final s in ((pl['songs'] as List?) ?? []).cast<Map>()) {
        final hash = s['hash'];
        if (hash == null) {
          miss++;
          continue;
        }
        final r = await Db.d.query('songs', columns: ['id'], where: 'hash=?', whereArgs: [hash]);
        if (r.isEmpty) {
          miss++;
          continue;
        }
        await Db.d.insert('playlist_songs', {'playlist_id': pid, 'song_id': r.first['id'], 'pos': pos++},
            conflictAlgorithm: ConflictAlgorithm.ignore);
        added++;
      }
    }
    return 'Đã nhập $made playlist • $added bài • $miss bài chưa có trong thư viện';
  }
}
