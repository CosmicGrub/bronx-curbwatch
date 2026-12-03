import 'dart:io';

/// What the app stores on this phone, in bytes. Measured, never estimated.
class StorageReport {
  const StorageReport({required this.dataBytes, required this.cacheBytes});

  /// App support directory: databases, photo vault, diagnostics log.
  final int dataBytes;

  /// Temporary directory: downloads in progress, export zips, picker copies. Safe to delete.
  final int cacheBytes;
  int get total => dataBytes + cacheBytes;

  static String human(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// Total size of the files under [dir] (0 when missing). Unreadable entries are skipped, not guessed.
Future<int> directorySize(Directory dir) async {
  if (!dir.existsSync()) return 0;
  var total = 0;
  try {
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is File) {
        try {
          total += await e.length();
        } on FileSystemException { /* silent-ok: best-effort file operation; the file may already be gone */
          continue; // file vanished while measuring
        }
      }
    }
  } on FileSystemException { /* silent-ok: best-effort file operation; the file may already be gone */
    return total;
  }
  return total;
}

/// Deletes everything inside [dir] but keeps [dir]. Returns the number of bytes freed.
Future<int> clearDirectory(Directory dir) async {
  if (!dir.existsSync()) return 0;
  final before = await directorySize(dir);
  try {
    await for (final e in dir.list(followLinks: false)) {
      try {
        await e.delete(recursive: true);
      } on FileSystemException { /* silent-ok: best-effort file operation; the file may already be gone */
        continue; // in use: leave it
      }
    }
  } on FileSystemException { /* silent-ok: best-effort file operation; the file may already be gone */
    // listing failed: report what is left below
  }
  return before - await directorySize(dir);
}

/// Measures what the app really stores: support dir (vault, log), the SQLite databases folder (curb data, vault rows,
/// settings; a separate folder on Android that the support dir does not contain) and the temp dir. A folder nested
/// inside another is counted once.
Future<StorageReport> measureStorage({required Directory support, required Directory databases, required Directory temp}) async {
  bool inside(Directory a, Directory b) => a.absolute.path == b.absolute.path || a.absolute.path.startsWith('${b.absolute.path}${Platform.pathSeparator}');
  var data = await directorySize(support);
  if (!inside(databases, support)) data += await directorySize(databases);
  final cache = inside(temp, support) || inside(temp, databases) ? 0 : await directorySize(temp);
  return StorageReport(dataBytes: data, cacheBytes: cache);
}
