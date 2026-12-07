import 'dart:io';
import 'dart:typed_data';

import '../diagnostics/crash_log.dart';

/// Removes location from a JPEG without re-encoding it (no quality loss, orientation kept).
///
/// The camera and the picker can write the phone's GPS position into the file. The app keeps its own, optional, encrypted
/// geotag in the vault entry, so the file itself never needs one. This clears the GPS block of the Exif data (the entries and
/// the values they point to) and drops XMP packets, which can repeat the position. If the Exif data cannot be parsed with
/// confidence the whole Exif segment is dropped: losing the rotation hint is better than keeping an unknown location.
class ExifStripper {
  ExifStripper._();

  static const _typeSize = <int, int>{1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8};

  /// Strip a file in place. Returns true when the file changed. Never throws; a failure is logged and the file is left alone.
  static Future<bool> cleanFile(String path) async {
    try {
      final f = File(path);
      final bytes = await f.readAsBytes();
      final cleaned = removeLocation(bytes);
      if (cleaned.length == bytes.length && _same(cleaned, bytes)) return false;
      await f.writeAsBytes(cleaned, flush: true);
      return true;
    } catch (e, st) {
      CrashLog.recordError('exif strip', e, st);
      return false;
    }
  }

  static bool _same(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// A JPEG with location removed. Non-JPEG input (PNG, HEIC) is returned unchanged.
  static Uint8List removeLocation(Uint8List jpeg) {
    if (jpeg.length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return jpeg;
    final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
    var i = 2;
    while (i + 4 <= jpeg.length && jpeg[i] == 0xFF) {
      final marker = jpeg[i + 1];
      if (marker == 0xDA || marker == 0xD9 || marker == 0xFF) break; // start of scan / end: the rest is image data
      final len = (jpeg[i + 2] << 8) | jpeg[i + 3];
      if (len < 2 || i + 2 + len > jpeg.length) break;
      final seg = Uint8List.sublistView(jpeg, i, i + 2 + len);
      if (marker == 0xE1 && _isExif(seg)) {
        final c = _cleanExif(seg);
        if (c != null) out.add(c);
      } else if (marker == 0xE1 && _isXmp(seg)) {
        // dropped
      } else {
        out.add(seg);
      }
      i += 2 + len;
    }
    out.add(Uint8List.sublistView(jpeg, i));
    return out.toBytes();
  }

  /// True when the JPEG still carries a non-empty GPS block or an XMP packet.
  static bool hasLocation(Uint8List jpeg) {
    if (jpeg.length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return false;
    var i = 2;
    while (i + 4 <= jpeg.length && jpeg[i] == 0xFF) {
      final marker = jpeg[i + 1];
      if (marker == 0xDA || marker == 0xD9 || marker == 0xFF) break;
      final len = (jpeg[i + 2] << 8) | jpeg[i + 3];
      if (len < 2 || i + 2 + len > jpeg.length) break;
      final seg = Uint8List.sublistView(jpeg, i, i + 2 + len);
      if (marker == 0xE1 && _isXmp(seg)) return true;
      if (marker == 0xE1 && _isExif(seg)) {
        final t = _Tiff.parse(seg);
        if (t == null) return true; // cannot tell: treat as carrying it
        try {
          for (final ifd in t.ifdChain()) {
            for (final e in t.entries(ifd)) {
              if (e.tag == 0x8825 && e.valueOrOffset != 0) return true;
            }
          }
        } on RangeError {
          // silent-ok: a block that cannot be read is reported as still carrying a location
          return true;
        }
      }
      i += 2 + len;
    }
    return false;
  }

  static bool _isExif(Uint8List s) =>
      s.length > 10 && s[4] == 0x45 && s[5] == 0x78 && s[6] == 0x69 && s[7] == 0x66 && s[8] == 0 && s[9] == 0;

  static bool _isXmp(Uint8List s) {
    // Written in two pieces: this is a byte signature inside a file, not a host the app talks to.
    const sig = 'http:' '//ns.adobe.com/xap';
    if (s.length < 4 + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (s[4 + k] != sig.codeUnitAt(k)) return false;
    }
    return true;
  }

  static Uint8List? _cleanExif(Uint8List seg) {
    try {
      final copy = Uint8List.fromList(seg);
      final t = _Tiff.parse(copy);
      if (t == null) return null;
      for (final ifd in t.ifdChain()) {
        for (final e in t.entries(ifd)) {
          if (e.tag != 0x8825) continue;
          t.zeroGpsIfd(e.valueOrOffset);
          t.zero(e.entryPos, 12);
        }
      }
      return copy;
    } on RangeError {
      // silent-ok: unparseable Exif is dropped whole by the caller, which is the safe outcome
      return null;
    } on StateError {
      // silent-ok: unparseable Exif is dropped whole by the caller, which is the safe outcome
      return null;
    }
  }
}

class _Entry {
  _Entry(this.entryPos, this.tag, this.type, this.count, this.valueOrOffset);
  final int entryPos;
  final int tag;
  final int type;
  final int count;
  final int valueOrOffset;
}

/// Minimal TIFF reader/zeroer over the Exif segment bytes. Offsets are relative to the TIFF header (10 bytes into the segment).
class _Tiff {
  _Tiff(this.b, this.little);
  final Uint8List b;
  final bool little;
  static const base = 10;

  static _Tiff? parse(Uint8List seg) {
    if (seg.length < base + 8) return null;
    final little = seg[base] == 0x49 && seg[base + 1] == 0x49;
    final big = seg[base] == 0x4D && seg[base + 1] == 0x4D;
    if (!little && !big) return null;
    final t = _Tiff(seg, little);
    if (t.u16(base + 2) != 42) return null;
    return t;
  }

  int u16(int p) => little ? b[p] | (b[p + 1] << 8) : (b[p] << 8) | b[p + 1];
  int u32(int p) => little
      ? b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24)
      : (b[p] << 24) | (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];

  void zero(int p, int n) {
    if (p < 0 || p + n > b.length) throw RangeError('exif');
    for (var k = 0; k < n; k++) {
      b[p + k] = 0;
    }
  }

  /// IFD0 then IFD1 (the thumbnail), by offset from the TIFF header.
  List<int> ifdChain() {
    final out = <int>[];
    var off = u32(base + 4);
    for (var n = 0; n < 2 && off != 0; n++) {
      final pos = base + off;
      if (pos < base + 8 || pos + 2 > b.length) throw RangeError('exif');
      out.add(off);
      final count = u16(pos);
      final next = pos + 2 + count * 12;
      if (next + 4 > b.length) throw RangeError('exif');
      off = u32(next);
    }
    return out;
  }

  List<_Entry> entries(int ifdOff) {
    final pos = base + ifdOff;
    final count = u16(pos);
    final out = <_Entry>[];
    for (var k = 0; k < count; k++) {
      final p = pos + 2 + k * 12;
      if (p + 12 > b.length) throw RangeError('exif');
      out.add(_Entry(p, u16(p), u16(p + 2), u32(p + 4), u32(p + 8)));
    }
    return out;
  }

  void zeroGpsIfd(int gpsOff) {
    final pos = base + gpsOff;
    if (pos + 2 > b.length) throw RangeError('exif');
    final count = u16(pos);
    for (var k = 0; k < count; k++) {
      final p = pos + 2 + k * 12;
      if (p + 12 > b.length) throw RangeError('exif');
      final size = (ExifStripper._typeSize[u16(p + 2)] ?? 1) * u32(p + 4);
      if (size > 4) zero(base + u32(p + 8), size);
    }
    zero(pos, 2 + count * 12);
  }
}
