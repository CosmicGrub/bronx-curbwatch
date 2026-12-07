import 'dart:io';
import 'dart:typed_data';

import 'package:bronx_curbwatch/core/privacy/exif_stripper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

List<int> _le16(int v) => [v & 255, v >> 8];
List<int> _le32(int v) => [v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255];
List<int> _entry(int tag, int type, int count, int value) => [..._le16(tag), ..._le16(type), ..._le32(count), ..._le32(value)];

/// A little-endian Exif block: orientation 6, plus a GPS IFD with a latitude whose 24 bytes of data are all 0xAB.
Uint8List _exifSegment() {
  final tiff = <int>[
    0x49, 0x49, 0x2A, 0x00, ..._le32(8), // header, IFD0 at 8
    ..._le16(2), ..._entry(0x0112, 3, 1, 6), ..._entry(0x8825, 4, 1, 38), ..._le32(0), // IFD0 (30 bytes)
    ..._le16(2), ..._entry(1, 2, 2, 0x4E), ..._entry(2, 5, 3, 68), ..._le32(0), // GPS IFD at 38 (30 bytes)
    ...List.filled(24, 0xAB), // latitude data at 68
  ];
  final body = [0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff];
  final len = body.length + 2;
  return Uint8List.fromList([0xFF, 0xE1, len >> 8, len & 255, ...body]);
}

Uint8List _jpegWith(List<Uint8List> segments) {
  final base = Uint8List.fromList(img.encodeJpg(img.Image(width: 8, height: 8)));
  return Uint8List.fromList([0xFF, 0xD8, for (final s in segments) ...s, ...base.sublist(2)]);
}

bool _contains(Uint8List hay, List<int> needle) {
  for (var i = 0; i + needle.length <= hay.length; i++) {
    var ok = true;
    for (var k = 0; k < needle.length; k++) {
      if (hay[i + k] != needle[k]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}

void main() {
  test('a JPEG with a GPS block is detected, cleaned, still decodes, and keeps its orientation', () {
    final jpg = _jpegWith([_exifSegment()]);
    expect(ExifStripper.hasLocation(jpg), isTrue);
    final clean = ExifStripper.removeLocation(jpg);
    expect(ExifStripper.hasLocation(clean), isFalse);
    expect(_contains(clean, List.filled(24, 0xAB)), isFalse, reason: 'the coordinate bytes are gone');
    expect(_contains(clean, _entry(0x0112, 3, 1, 6)), isTrue, reason: 'orientation survives');
    expect(img.decodeJpg(clean), isNotNull);
    expect(clean.length, jpg.length, reason: 'zeroed in place, not re-encoded');
  });

  test('an XMP packet is dropped', () {
    const sig = 'http://ns.adobe.com/xap/1.0/\u0000<x:xmpmeta>gps</x:xmpmeta>';
    final body = [...sig.codeUnits];
    final len = body.length + 2;
    final xmp = Uint8List.fromList([0xFF, 0xE1, len >> 8, len & 255, ...body]);
    final jpg = _jpegWith([xmp]);
    expect(ExifStripper.hasLocation(jpg), isTrue);
    final clean = ExifStripper.removeLocation(jpg);
    expect(ExifStripper.hasLocation(clean), isFalse);
    expect(img.decodeJpg(clean), isNotNull);
  });

  test('a JPEG with no location is returned byte-for-byte', () {
    final jpg = _jpegWith(const []);
    expect(ExifStripper.hasLocation(jpg), isFalse);
    expect(ExifStripper.removeLocation(jpg), jpg);
  });

  test('Exif that cannot be parsed is dropped rather than kept', () {
    final bad = _exifSegment();
    // point IFD0 far outside the block
    bad[4 + 6 + 4] = 0xFF;
    bad[4 + 6 + 5] = 0xFF;
    final jpg = _jpegWith([bad]);
    final clean = ExifStripper.removeLocation(jpg);
    expect(_contains(clean, [0x45, 0x78, 0x69, 0x66]), isFalse);
    expect(img.decodeJpg(clean), isNotNull);
  });

  test('a PNG passes through unchanged', () {
    final png = Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)));
    expect(ExifStripper.removeLocation(png), png);
  });

  test('cleanFile rewrites the file and reports a change only when it changed', () async {
    final dir = await Directory.systemTemp.createTemp('exif');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/a.jpg')..writeAsBytesSync(_jpegWith([_exifSegment()]));
    expect(await ExifStripper.cleanFile(f.path), isTrue);
    expect(ExifStripper.hasLocation(f.readAsBytesSync()), isFalse);
    expect(await ExifStripper.cleanFile(f.path), isFalse);
    expect(await ExifStripper.cleanFile('${dir.path}/missing.jpg'), isFalse);
  });
}
