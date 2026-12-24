/// What the student picked or scanned, kept until the portal's page has it.
///
/// Android's photo library, Files and camera app are other apps: ours goes to
/// the background behind them, where a phone short of memory closes the page
/// (24 Dec 2026: 31 times in a day on one student's Android 17 phone), and
/// sometimes the whole app. The app put the page back where the student was,
/// but the photos had nobody to go to, and the student picked them again.
///
/// So the portal gives each pick and each scan a tag that only its page and
/// this app know, and leaves it in a note on the phone. The page that takes the
/// first one's place reads the note and asks for the rest with
/// `FoorsaShellKeptFiles` (`src/portal/interruptedPick.ts` in foorsa-reward).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'bridge_files.dart';

/// A file the student chose: the app's own copy of it on the phone.
typedef KeptFile = ({String name, String path});

/// The chosen files as a page reads them all at once.
Future<Map<String, dynamic>> filesForPage(List<KeptFile> files) async {
  if (files.isEmpty) return {'cancelled': true};
  try {
    return {
      'files': [for (final file in files) await bridgeFileEntry(file.name, await File(file.path).readAsBytes())],
    };
  } catch (_) {
    return {'cancelled': true};
  }
}

/// The tag of a pick as the portal makes it (a time and a UUID), or null.
String? keptTag(Object? value) =>
    value is String && RegExp(r'^[0-9A-Za-z-]{8,80}$').hasMatch(value) ? value : null;

/// One pick or scan at a time: a new one lets the one before go. Files stay on
/// disk and cross to the page one by one; a scan's pages stay in memory only.
class KeptFiles {
  /// As long as the portal's note is read (INTERRUPTED_PICK_MS).
  static const keepFor = Duration(minutes: 15);

  _Kept? _kept;
  Timer? _timer;

  /// The camera or a picker opens under [tag].
  void opened(String tag) => _keep(_Kept(tag, open: true));

  /// What the student chose: nothing when they cancelled.
  void picked(String tag, List<KeptFile> files) =>
      _keep(_Kept(tag, files: files, scan: files.isEmpty ? {'cancelled': true} : null));

  /// The scanner's answer, as the page that asked for it is given it.
  void scanned(String tag, Map<String, dynamic> scan) => _keep(_Kept(tag, scan: scan));

  /// Android closed the whole app behind [pick], and has started it again: a
  /// page that asks is told to wait while image_picker says what was chosen. It
  /// keeps nothing of the phone's Files app.
  Future<void> takeUp(OpenPick pick) async {
    opened(pick.tag);
    await OpenPick.clear();
    var files = const <KeptFile>[];
    try {
      if (pick.mode != 'file') files = await lostPhotos();
    } catch (_) {
      // The page says it was lost.
    }
    // The student may have picked again meanwhile.
    if (_of(pick.tag) == null) return;
    if (files.isEmpty) {
      done(pick.tag);
    } else if (pick.mode == 'camera') {
      scanned(pick.tag, await filesForPage(files));
    } else {
      picked(pick.tag, files);
    }
  }

  /// What a page is told about [tag]: nothing kept, still open, or ready.
  Map<String, Object> look(String tag) {
    final kept = _of(tag);
    if (kept == null) return {'state': 'none'};
    if (kept.open) return {'state': 'open'};
    if (kept.scan?['cancelled'] == true) return {'state': 'cancelled'};
    return {'state': 'ready', if (kept.scan == null) 'kept': names(kept.files)};
  }

  /// The file at [index], as the portal reads one; null when it is not there.
  Future<Map<String, dynamic>?> take(String tag, Object? index) async {
    final files = _of(tag)?.files ?? const <KeptFile>[];
    if (index is! num || index < 0 || index >= files.length) return null;
    final file = files[index.toInt()];
    try {
      return await bridgeFileEntry(file.name, await File(file.path).readAsBytes());
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? scan(String tag) => _of(tag)?.scan;

  /// The page has it, or wants nothing: the app's copies go.
  void done(String tag) {
    if (_of(tag) != null) _keep(null);
  }

  void dispose() => _keep(null);

  static List<Map<String, String>> names(List<KeptFile> files) =>
      [for (final file in files) {'name': file.name, 'mime': bridgeMime(file.name)}];

  _Kept? _of(String tag) => _kept?.tag == tag ? _kept : null;

  void _keep(_Kept? next) {
    _timer?.cancel();
    final before = _kept;
    _kept = next;
    // An open picker is waited for however long the student takes.
    _timer = next == null || next.open ? null : Timer(keepFor, () => _keep(null));
    if (before != null && before.files.isNotEmpty) unawaited(_deleteCopies(before.files));
  }

  /// The pickers copy each file into the app's temporary folders; nothing
  /// outside them is ever touched.
  static Future<void> _deleteCopies(List<KeptFile> files) async {
    final ours = [Directory.systemTemp.path];
    try {
      ours.add((await getTemporaryDirectory()).path);
    } catch (_) {/* The other one, then. */}
    for (final file in files) {
      if (file.path.contains('/../') || !ours.any((folder) => file.path.startsWith('$folder/'))) continue;
      try {
        await File(file.path).delete();
      } catch (_) {
        // Gone already, or left to the phone, which empties these folders.
      }
    }
  }
}

class _Kept {
  const _Kept(this.tag, {this.open = false, this.files = const [], this.scan});

  final String tag;
  final bool open;
  final List<KeptFile> files;
  final Map<String, dynamic>? scan;
}

/// The pick that is open in another app, noted on the phone while it is: when
/// Android closes the whole app behind it, the app that starts again opens on
/// the student's page and takes what they chose from image_picker
/// ([lostPhotos]), which keeps it but not what it was for.
class OpenPick {
  const OpenPick({required this.tag, required this.mode, required this.page});

  final String tag;

  /// 'photo', 'camera' (the phone's own camera app) or 'file'.
  final String mode;
  final Uri page;

  static Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/open-pick.json');

  Future<void> write() async {
    try {
      final note = {'tag': tag, 'mode': mode, 'page': '$page', 'at': DateTime.now().millisecondsSinceEpoch};
      await (await _file()).writeAsString(jsonEncode(note), flush: true);
    } catch (_) {
      // The pick works without it, unless Android closes the app meanwhile.
    }
  }

  static Future<void> clear() async {
    try {
      await (await _file()).delete();
    } catch (_) {
      // None was open.
    }
  }

  /// The pick the app was closed behind, or null: none, or too long ago.
  static Future<OpenPick?> read() async {
    try {
      final note = jsonDecode(await (await _file()).readAsString());
      final since = DateTime.now().millisecondsSinceEpoch - (note['at'] as int);
      final tag = keptTag(note['tag']);
      if (tag == null || since < 0 || since > KeptFiles.keepFor.inMilliseconds) return null;
      return OpenPick(tag: tag, mode: note['mode'] as String, page: Uri.parse(note['page'] as String));
    } catch (_) {
      return null;
    }
  }
}

/// What image_picker kept for an app Android closed meanwhile. It is still
/// copying the photos as the app starts, so it is asked for [tries] seconds.
Future<List<KeptFile>> lostPhotos({int tries = 10}) async {
  for (var i = 0; i < tries; i++) {
    if (i > 0) await Future<void>.delayed(const Duration(seconds: 1));
    final lost = await ImagePicker().retrieveLostData();
    if (lost.exception != null) break;
    final files = lost.files ?? const <XFile>[];
    if (files.isEmpty) continue;
    // Kept in no order; a phone numbers its photos as it takes them.
    return [for (final file in files) (name: file.name, path: file.path)]
      ..sort((a, b) => a.name.compareTo(b.name));
  }
  return const [];
}
