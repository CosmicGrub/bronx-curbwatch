// ignore_for_file: deprecated_member_use
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'photo_vault.dart';

/// Shows a vault photo that may be encrypted at rest. Decrypts through [PhotoVault], shows [placeholder] while loading
/// or when the file is missing/unreadable. Never throws.
class SecureImage extends StatefulWidget {
  const SecureImage({super.key, required this.path, this.width, this.height, this.cacheWidth, this.fit = BoxFit.cover, this.placeholder, this.semanticLabel, this.vault});
  final String path;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final BoxFit fit;
  final Widget? placeholder;
  final String? semanticLabel;

  /// Defaults to [PhotoVault.instance].
  final PhotoVault? vault;

  @override
  State<SecureImage> createState() => _SecureImageState();
}

class _SecureImageState extends State<SecureImage> {
  late Future<Uint8List?> _bytes = _load();

  Future<Uint8List?> _load() => (widget.vault ?? PhotoVault.instance).read(widget.path);

  @override
  void didUpdateWidget(SecureImage old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _bytes = _load();
  }

  @override
  Widget build(BuildContext context) {
    final fallback = widget.placeholder ?? const Icon(Icons.receipt_long);
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snap) {
        final b = snap.data;
        if (b == null) return SizedBox(width: widget.width, height: widget.height, child: Center(child: fallback));
        return Image.memory(
          b,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          cacheWidth: widget.cacheWidth,
          semanticLabel: widget.semanticLabel,
          excludeFromSemantics: widget.semanticLabel == null,
          errorBuilder: (_, __, ___) => SizedBox(width: widget.width, height: widget.height, child: Center(child: fallback)),
        );
      },
    );
  }
}
