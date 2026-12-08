import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// Chỉ lưu TÊN file (không lưu đường dẫn tuyệt đối) vì thư mục app trên iOS có thể đổi sau khi cập nhật.
class Song {
  final Map<String, Object?> m;
  Song(Map<String, Object?> raw) : m = Map.unmodifiable(raw);
  int get id => m['id'] as int;
  String get title => (m['title'] as String?) ?? 'Không rõ bài hát';
  String get artist => (m['artist'] as String?) ?? 'Không rõ nghệ sĩ';
  String get album => (m['album'] as String?) ?? 'Không rõ album';
  int get duration => (m['duration'] as int?) ?? 0;
  int get size => (m['size'] as int?) ?? 0;
  bool get fav => m['fav'] == 1;
  int get plays => (m['plays'] as int?) ?? 0;
  String get file => p.join(Db.root, 'music', m['file'] as String);
  String? get cover {
    final c = m['cover'] as String?;
    return c == null ? null : p.join(Db.root, 'covers', c);
  }
}

const _statsSql = 'CREATE TABLE IF NOT EXISTS daily_stats(day TEXT PRIMARY KEY, ms INTEGER)';

String dayKey(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

class Db {
  static late Database d;
  static late String root;

  static Future<void> init() async {
    root = (await getApplicationSupportDirectory()).path;
    await Directory(p.join(root, 'music')).create(recursive: true);
    await Directory(p.join(root, 'covers')).create(recursive: true);
    d = await openDatabase(p.join(root, 'my_music.db'), version: 2,
        onUpgrade: (db, old, _) async {
          if (old < 2) await db.execute(_statsSql);
        },
        onCreate: (db, _) async {
      for (final s in [
        'CREATE TABLE songs(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, artist TEXT, album TEXT, file TEXT, cover TEXT, duration INTEGER, size INTEGER, hash TEXT UNIQUE, added INTEGER, plays INTEGER DEFAULT 0, fav INTEGER DEFAULT 0, last_played INTEGER DEFAULT 0)',
        'CREATE TABLE playlists(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, cover TEXT)',
        'CREATE TABLE playlist_songs(playlist_id INTEGER, song_id INTEGER, pos INTEGER, PRIMARY KEY(playlist_id, song_id))',
        'CREATE TABLE history(id INTEGER PRIMARY KEY AUTOINCREMENT, song_id INTEGER, ts INTEGER)',
        'CREATE TABLE settings(k TEXT PRIMARY KEY, v TEXT)',
        _statsSql,
      ]) {
        await db.execute(s);
      }
    });
  }

  static Future<List<Song>> songs({String? where, List<Object?>? args, String order = 'added DESC', int? limit}) async =>
      (await d.query('songs', where: where, whereArgs: args, orderBy: order, limit: limit)).map(Song.new).toList();

  static Future<String?> get(String k) async {
    final r = await d.query('settings', where: 'k=?', whereArgs: [k]);
    return r.isEmpty ? null : r.first['v'] as String;
  }

  static Future<void> set(String k, String v) =>
      d.insert('settings', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);
}
