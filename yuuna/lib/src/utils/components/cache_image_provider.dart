import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// ignore_for_file: deprecated_member_use

/// https://stackoverflow.com/questions/67963713/how-to-cache-memory-image-using-image-memory-or-memoryimage-flutter
/// https://gist.github.com/darmawan01/9be266df44594ea59f07032e325ffa3b
class CacheImageProvider extends ImageProvider<CacheImageProvider> {
  /// Make an [ImageProvider] that caches [MemoryImage].
  ///
  /// [loadBytes] is only called when the image is not already in the image
  /// cache under [tag]. Taking the bytes themselves meant every build of
  /// every thumbnail decoded its base64 again just to make a provider that
  /// then found the image cached.
  CacheImageProvider(this.tag, this.loadBytes);

  /// The cache id use to get cache.
  final String tag;

  /// Produces the bytes of the image to cache.
  final Uint8List Function() loadBytes;

  // Must be `loadImage`: Flutter removed `ImageProvider.load`, so a method
  // named `load` no longer overrides anything and the base class returned a
  // placeholder completer that never produced a frame (blank thumbnails).
  @override
  ImageStreamCompleter loadImage(
      CacheImageProvider key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(decode),
      scale: 1,
      debugLabel: tag,
      informationCollector: () sync* {
        yield ErrorDescription('Tag: $tag');
      },
    );
  }

  Future<Codec> _loadAsync(ImageDecoderCallback decode) async {
    // the DefaultCacheManager() encapsulation, it get cache from local storage.
    final Uint8List bytes = loadBytes();

    if (bytes.lengthInBytes == 0) {
      // The file may become available later.
      PaintingBinding.instance.imageCache.evict(this);
      throw StateError('$tag is empty and cannot be loaded as an image.');
    }

    return decode(await ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  Future<CacheImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<CacheImageProvider>(this);
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    bool res = other is CacheImageProvider && other.tag == tag;
    return res;
  }

  @override
  int get hashCode => tag.hashCode;

  @override
  String toString() =>
      '${objectRuntimeType(this, 'CacheImageProvider')}("$tag")';
}
