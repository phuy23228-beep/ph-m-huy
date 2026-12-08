import 'dart:io';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'db.dart';

class Importer {
  static final progress = ValueNotifier<double>(0);

  static Future<List<PlatformFile>?> pick() async {
    final r = await FilePicker.platform.pickFiles(
        allowMultiple: true, type: FileType.custom, allowedExtensions: ['mp3', 'wav', 'm4a', 'aac', 'flac']);
    return r?.files;
  }

  /// Trả về chuỗi tóm tắt kết quả.
  static Future<String> run(List<PlatformFile> files) async {
    int ok = 0, dup = 0, bad = 0;
    for (var i = 0; i < files.length; i++) {
      progress.value = i / files.length;
      final path = files[i].path;
      if (path == null) {
        bad++;
        continue;
      }
      File? copied;
      File? coverFile;
      try {
        final src = File(path);
        if (!await src.exists() || await src.length() == 0) {
          bad++;
          continue;
        }
        final h = (await sha1.bind(src.openRead()).first).toString();
        if ((await Db.d.query('songs', where: 'hash=?', whereArgs: [h])).isNotEmpty) {
          dup++;
          continue;
        }
        final name = '$h${p.extension(path).toLowerCase()}';
        copied = await src.copy(p.join(Db.root, 'music', name));

        String title = p.basenameWithoutExtension(path), artist = 'Không rõ nghệ sĩ', album = 'Không rõ album';
        int dur = 0;
        String? cover;
        try {
          final md = readMetadata(copied, getImage: true);
          if ((md.title ?? '').trim().isNotEmpty) title = md.title!.trim();
          if ((md.artist ?? '').trim().isNotEmpty) artist = md.artist!.trim();
          if ((md.album ?? '').trim().isNotEmpty) album = md.album!.trim();
          dur = md.duration?.inMilliseconds ?? 0;
          if (md.pictures.isNotEmpty && md.pictures.first.bytes.isNotEmpty) {
            cover = '$h.jpg';
            coverFile = File(p.join(Db.root, 'covers', cover));
            await coverFile.writeAsBytes(md.pictures.first.bytes);
          }
        } catch (_) {}

        await Db.d.insert('songs', {
          'title': title, 'artist': artist, 'album': album, 'file': name, 'cover': cover,
          'duration': dur, 'size': await copied.length(), 'hash': h,
          'added': DateTime.now().millisecondsSinceEpoch,
        });
        ok++;
      } catch (_) {
        bad++;
        try {
          await copied?.delete();
        } catch (_) {}
        try {
          await coverFile?.delete();
        } catch (_) {}
      }
    }
    progress.value = 1;
    return 'Đã thêm $ok bài • Trùng $dup • Lỗi/không hỗ trợ $bad';
  }
}
