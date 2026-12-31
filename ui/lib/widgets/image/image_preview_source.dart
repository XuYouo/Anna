import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A preview and its thumbnail share the same source. Only the full-screen
/// viewer requests an image at the original resolution.
sealed class ImagePreviewSource {
  ImageProvider<Object> get provider;

  ImageProvider<Object> thumbnail(BuildContext context, double logicalSize) {
    final pixels = (logicalSize * MediaQuery.devicePixelRatioOf(context))
        .ceil();
    return ResizeImage(
      provider,
      width: pixels,
      height: pixels,
      policy: ResizeImagePolicy.fit,
    );
  }

  static final _cache = InlineImageCache();

  static MemoryImageSource? fromDataUrl(String value) {
    final bytes = _cache.decode(value);
    return bytes == null ? null : MemoryImageSource(bytes);
  }
}

class FileImageSource extends ImagePreviewSource {
  final String path;
  FileImageSource(this.path);

  @override
  ImageProvider<Object> get provider => FileImage(File(path));
}

class NetworkImageSource extends ImagePreviewSource {
  final String url;
  NetworkImageSource(this.url);

  @override
  ImageProvider<Object> get provider => NetworkImage(url);
}

class MemoryImageSource extends ImagePreviewSource {
  final Uint8List bytes;
  MemoryImageSource(this.bytes);

  @override
  ImageProvider<Object> get provider => MemoryImage(bytes);
}

/// Flutter's memory image keys compare the byte arrays by identity. Reuse a
/// decoded array across rebuilds, accounting for both the exact URL key and
/// the bytes. Oversized images remain viewable without displacing the cache.
class InlineImageCache {
  InlineImageCache({this.maxBytes = 16 * 1024 * 1024, this.maxEntries = 40});

  final int maxBytes;
  final int maxEntries;
  final _entries = <String, Uint8List>{};
  int _size = 0;

  // Use the UTF-16 upper bound even on runtimes with compact ASCII strings.
  static int _cost(String key, Uint8List bytes) =>
      key.length * 2 + bytes.lengthInBytes;

  Uint8List? decode(String value) {
    final cached = _entries.remove(value);
    if (cached != null) {
      _entries[value] = cached;
      return cached;
    }
    final comma = value.indexOf(',');
    if (comma < 0 || comma + 1 >= value.length) return null;
    final Uint8List bytes;
    try {
      bytes = base64.decoder.convert(value, comma + 1);
    } on FormatException {
      return null;
    }
    final cost = _cost(value, bytes);
    if (cost > maxBytes || maxEntries <= 0) return bytes;
    while (_entries.length >= maxEntries || _size + cost > maxBytes) {
      final key = _entries.keys.first;
      _size -= _cost(key, _entries.remove(key)!);
    }
    _entries[value] = bytes;
    _size += cost;
    return bytes;
  }
}
