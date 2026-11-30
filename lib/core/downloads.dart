import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'json_work.dart';
import 'narration.dart';

/// How a save ended.
enum SaveResult { saved, stopped, noWifi }

/// Books saved on the phone with their chapters and narration, so they read and play without internet.
/// Everything lives in the app's private support folder. Only public library content is stored.
class Downloads extends ChangeNotifier {
  Downloads(this.api);

  final Api api;
  Directory? _root;
  Map<String, dynamic> _books = {};
  Map<String, dynamic> _chapters = {};

  /// Book id to share saved so far, from 0 to 1, while a save is running.
  final Map<String, double> progress = {};

  /// Saves the reader asked to stop. Each one ends at the next chapter or audio file.
  final Set<String> _stopping = {};

  /// Stops a save and removes what it had saved so far.
  void stop(String bookId) {
    if (progress.containsKey(bookId)) {
      _stopping.add(bookId);
    }
  }

  Future<void> load() async {
    try {
      _root = Directory('${(await getApplicationSupportDirectory()).path}/library');
      final index = File('${_root!.path}/index.json');
      if (await index.exists()) {
        final data = jsonDecode(await index.readAsString()) as Map;
        _books = Map<String, dynamic>.from(data['books'] as Map? ?? const {});
        _chapters = Map<String, dynamic>.from(data['chapters'] as Map? ?? const {});
      }
    } on Object {
      _books = {};
      _chapters = {};
    }
    notifyListeners();
  }

  List<Map<String, dynamic>> get books {
    final rows = [for (final row in _books.values) Map<String, dynamic>.from(row as Map)];
    rows.sort((a, b) => (b['saved_at'] ?? '').toString().compareTo((a['saved_at'] ?? '').toString()));
    return rows;
  }

  bool has(String bookId) => _books.containsKey(bookId);

  /// True when only some chapters of the book are saved, as when a reader picks surahs of the Quran.
  bool partial(String bookId) => (_books[bookId] as Map?)?['partial'] == true;

  /// Ids of the chapters of a book saved so far.
  Set<String> savedChapters(String bookId) => {
    for (final entry in _chapters.entries)
      if (entry.value == bookId) entry.key,
  };

  /// Space audio takes on the phone, about 16 KB a second when the server does not know the file size.
  static int trackBytes(Map track) {
    final bytes = (track['bytes'] as num?)?.toInt() ?? 0;
    return bytes > 0 ? bytes : ((track['seconds'] as num?)?.toInt() ?? 0) * 16000;
  }

  /// The tracks a save keeps for a chapter: every narration, and of the Quran recitations only the [reciter]'s.
  static List<Map> keptTracks(List tracks, String? reciter) {
    final rows = [for (final row in tracks) row as Map];
    final arabic = rows.where((t) => t['language'] == 'ar').toList();
    final chosen = arabic.where((t) => t['narrator'] == reciter).firstOrNull ?? arabic.firstOrNull;
    return [for (final t in rows) if (t['language'] != 'ar' || identical(t, chosen)) t];
  }

  static Future<bool> _onWifi() async {
    final links = await Connectivity().checkConnectivity();
    return links.contains(ConnectivityResult.wifi) || links.contains(ConnectivityResult.ethernet);
  }

  Future<Map<String, dynamic>?> book(String bookId) => _readJson(has(bookId) ? 'books/$bookId/book.json' : null);

  Future<Map<String, dynamic>?> chapter(String chapterId) async {
    final bookId = _chapters[chapterId];
    final data = await _readJson(bookId == null ? null : 'books/$bookId/chapters/$chapterId.json');
    if (data == null) {
      return null;
    }
    // Audio is stored by a path inside the library folder, because the app folder can move on updates.
    for (final entry in (data['audio'] as List? ?? const [])) {
      final audio = entry as Map;
      if (audio['file'] != null) {
        audio['file'] = '${_root!.path}/books/$bookId/${audio['file']}';
      }
    }
    return data;
  }

  /// Saves a book with its chapters and narration. It runs on its own, so the reader can leave the book's page
  /// while it saves. Chapters come in batches, and a save that fails part way carries on from there next time.
  /// With [only] just those chapters are saved, next to any saved before. With [wifiOnly] the save waits for
  /// nothing: it ends when the phone is off Wi-Fi and keeps what it saved.
  Future<SaveResult> save(String bookId, {Set<String>? only, bool wifiOnly = false}) async {
    final root = _root;
    if (root == null || progress.containsKey(bookId)) {
      return SaveResult.stopped;
    }
    if (only != null) {
      return _saveSome(root, bookId, only, wifiOnly);
    }
    if (wifiOnly && !await _onWifi()) {
      return SaveResult.noWifi;
    }
    progress[bookId] = 0;
    notifyListeners();
    final work = Directory('${root.path}/books/$bookId.part');
    var finished = false;
    var stopped = false;
    void checkStop() {
      if (_stopping.contains(bookId)) {
        throw const _Stopped();
      }
    }

    try {
      await Directory('${work.path}/chapters').create(recursive: true);
      final book = Map<String, dynamic>.from(await _retry(() => api.get('books/$bookId')) as Map);
      // Only the chosen Quran reciter is saved, so a book does not take several times the space.
      final reciter = (await SharedPreferences.getInstance()).getString('reciter');
      final chapters = [for (final row in (book['chapters'] as List? ?? const [])) Map<String, dynamic>.from(row as Map)];
      final total = chapters.isEmpty ? 1 : chapters.length;
      var done = 0;
      int? next = 0;
      while (next != null) {
        final start = next;
        final batch = Map<String, dynamic>.from(await _retry(() => api.get('books/$bookId/chapters', query: {'start': '$start'})) as Map);
        for (final row in (batch['results'] as List? ?? const [])) {
          checkStop();
          final data = Map<String, dynamic>.from(row as Map);
          final chapterId = data['id'].toString();
          final saved = File('${work.path}/chapters/$chapterId.json');
          if (!await saved.exists()) {
            final recitation = Narration.pickTrack(data, 'ar', reciter: reciter);
            for (final entry in (data['audio'] as List? ?? const [])) {
              final audio = entry as Map;
              final url = (audio['url'] ?? '').toString();
              if (url.isEmpty || (audio['language'] == 'ar' && recitation != null && audio['narrator'] != recitation['narrator'])) {
                continue;
              }
              final name = 'audio/$chapterId-${audio['language']}${_extension(url)}';
              final file = File('${work.path}/$name');
              if (!await file.exists()) {
                checkStop();
                await _retry(() => api.download(url, file));
              }
              audio['file'] = name;
            }
            final text = await encodeJson(data);
            await saved.writeAsString(text);
          }
          done++;
          progress[bookId] = done / total;
          notifyListeners();
        }
        next = (batch['next_start'] as num?)?.toInt();
        checkStop();
      }
      await File('${work.path}/book.json').writeAsString(jsonEncode(book));
      final folder = Directory('${root.path}/books/$bookId');
      if (await folder.exists()) {
        await folder.delete(recursive: true);
      }
      await work.rename(folder.path);
      finished = true;
      _chapters.removeWhere((_, owner) => owner == bookId);
      for (final chapter in chapters) {
        _chapters[chapter['id'].toString()] = bookId;
      }
      _books[bookId] = {
        for (final key in ['id', 'title', 'arabic_title', 'author', 'author_arabic', 'subject', 'cover_colour']) key: book[key],
        'saved_at': DateTime.now().toIso8601String(),
      };
      await _writeIndex();
    } on _Stopped {
      stopped = true;
    } finally {
      // After a failure what was saved stays in the work folder, so the next try continues from there.
      // A save the reader stopped leaves nothing behind.
      if ((finished || stopped) && await work.exists()) {
        await work.delete(recursive: true);
      }
      _stopping.remove(bookId);
      progress.remove(bookId);
      notifyListeners();
    }
    return stopped ? SaveResult.stopped : SaveResult.saved;
  }

  /// Saves chosen chapters straight into the book's folder, one at a time, so stopping keeps what is done.
  Future<SaveResult> _saveSome(Directory root, String bookId, Set<String> only, bool wifiOnly) async {
    progress[bookId] = 0;
    notifyListeners();
    final folder = Directory('${root.path}/books/$bookId');
    var result = SaveResult.saved;
    try {
      await Directory('${folder.path}/chapters').create(recursive: true);
      final book = Map<String, dynamic>.from(await _retry(() => api.get('books/$bookId')) as Map);
      await File('${folder.path}/book.json').writeAsString(jsonEncode(book));
      final reciter = (await SharedPreferences.getInstance()).getString('reciter');
      final chapters = [for (final row in (book['chapters'] as List? ?? const [])) Map<String, dynamic>.from(row as Map)];
      final order = [for (final chapter in chapters) chapter['id'].toString()];
      final wanted = [for (final id in order) if (only.contains(id) && !File('${folder.path}/chapters/$id.json').existsSync()) id];
      final total = wanted.isEmpty ? 1 : wanted.length;
      var done = 0;
      final kept = <String>{};

      Future<void> keep(Map<String, dynamic> data) async {
        final chapterId = data['id'].toString();
        final recitation = Narration.pickTrack(data, 'ar', reciter: reciter);
        for (final entry in (data['audio'] as List? ?? const [])) {
          final audio = entry as Map;
          final url = (audio['url'] ?? '').toString();
          if (url.isEmpty || (audio['language'] == 'ar' && recitation != null && audio['narrator'] != recitation['narrator'])) {
            continue;
          }
          final name = 'audio/$chapterId-${audio['language']}${_extension(url)}';
          final file = File('${folder.path}/$name');
          if (!await file.exists()) {
            if (_stopping.contains(bookId)) {
              throw const _Stopped();
            }
            if (wifiOnly && !await _onWifi()) {
              throw const _NoWifi();
            }
            await _retry(() => api.download(url, file));
          }
          audio['file'] = name;
        }
        await File('${folder.path}/chapters/$chapterId.json').writeAsString(await encodeJson(data));
        _chapters[chapterId] = bookId;
        kept.add(chapterId);
        final saved = savedChapters(bookId).length;
        _books[bookId] = {
          for (final key in ['id', 'title', 'arabic_title', 'author', 'author_arabic', 'subject', 'cover_colour']) key: book[key],
          'saved_at': DateTime.now().toIso8601String(),
          'partial': saved < chapters.length,
        };
        await _writeIndex();
        done++;
        progress[bookId] = done / total;
        notifyListeners();
      }

      // Chapters come in the server's batches of 20, asking only for batches that hold a chapter still wanted.
      final starts = {for (final id in wanted) order.indexOf(id) ~/ 20 * 20}.toList()..sort();
      for (final start in starts) {
        if (_stopping.contains(bookId)) {
          throw const _Stopped();
        }
        final batch = Map<String, dynamic>.from(await _retry(() => api.get('books/$bookId/chapters', query: {'start': '$start'})) as Map);
        for (final row in (batch['results'] as List? ?? const [])) {
          final data = Map<String, dynamic>.from(row as Map);
          if (wanted.contains(data['id'].toString()) && !kept.contains(data['id'].toString())) {
            await keep(data);
          }
        }
      }
      // Anything a batch did not carry is fetched on its own.
      for (final id in wanted.where((id) => !kept.contains(id)).toList()) {
        if (_stopping.contains(bookId)) {
          throw const _Stopped();
        }
        await keep(Map<String, dynamic>.from(await _retry(() => api.get('chapters/$id')) as Map));
      }
    } on _Stopped {
      result = SaveResult.stopped;
    } on _NoWifi {
      result = SaveResult.noWifi;
    } finally {
      _stopping.remove(bookId);
      progress.remove(bookId);
      notifyListeners();
    }
    return result;
  }

  /// Tries again after a pause when the connection drops or the server asks the app to slow down.
  Future<T> _retry<T>(Future<T> Function() call) async {
    const waits = [2, 5, 15, 30, 60];
    for (var attempt = 0;; attempt++) {
      try {
        return await call();
      } on ApiException catch (error) {
        final passing = error.isOffline || error.status == 429 || error.status >= 500;
        if (!passing || attempt >= waits.length) {
          rethrow;
        }
        await Future<void>.delayed(Duration(seconds: waits[attempt]));
      }
    }
  }

  /// Space a saved book takes on the phone, in bytes.
  Future<int> sizeOf(String bookId) async {
    final root = _root;
    final folder = root == null ? null : Directory('${root.path}/books/$bookId');
    if (folder == null || !await folder.exists()) {
      return 0;
    }
    var total = 0;
    await for (final entry in folder.list(recursive: true, followLinks: false)) {
      if (entry is File) {
        total += await entry.length();
      }
    }
    return total;
  }

  Future<void> remove(String bookId) async {
    final root = _root;
    if (root == null) {
      return;
    }
    for (final folder in [Directory('${root.path}/books/$bookId'), Directory('${root.path}/books/$bookId.part')]) {
      if (await folder.exists()) {
        await folder.delete(recursive: true);
      }
    }
    _books.remove(bookId);
    _chapters.removeWhere((_, owner) => owner == bookId);
    await _writeIndex();
    notifyListeners();
  }

  String _extension(String url) {
    final path = Uri.parse(url).path;
    final dot = path.lastIndexOf('.');
    final ext = dot < 0 ? '' : path.substring(dot).toLowerCase();
    return const ['.mp3', '.m4a', '.aac', '.ogg', '.opus', '.wav'].contains(ext) ? ext : '.mp3';
  }

  Future<Map<String, dynamic>?> _readJson(String? relative) async {
    if (relative == null || _root == null) {
      return null;
    }
    try {
      final file = File('${_root!.path}/$relative');
      if (!await file.exists()) {
        return null;
      }
      final text = await file.readAsString();
      return await decodeMap(text);
    } on Object {
      return null;
    }
  }

  Future<void> _writeIndex() async {
    final index = File('${_root!.path}/index.json');
    await index.parent.create(recursive: true);
    final temp = File('${index.path}.tmp');
    await temp.writeAsString(jsonEncode({'books': _books, 'chapters': _chapters}));
    await temp.rename(index.path);
  }
}

class _Stopped implements Exception {
  const _Stopped();
}

class _NoWifi implements Exception {
  const _NoWifi();
}
