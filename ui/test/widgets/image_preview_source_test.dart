import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/widgets/image/image_preview_source.dart';

void main() {
  String data(int byte, {int length = 3}) =>
      'data:image/png;base64,${base64Encode(List.filled(length, byte))}';
  test(
    'hit order and byte cost include both the data URL and its decoded image',
    () {
      final a = data(1), b = data(2), c = data(3);
      final cache = InlineImageCache(maxBytes: 2 * (a.length * 2 + 3));
      final first = cache.decode(a);
      final second = cache.decode(b);
      expect(cache.decode(a), same(first));
      expect(cache.decode(c), [3, 3, 3]);
      expect(cache.decode(a), same(first));
      expect(cache.decode(b), isNot(same(second)));
      expect(cache.decode('data:image/png;base64,!'), isNull);
    },
  );

  test(
    'oversized images remain usable and leave the reusable entries intact',
    () {
      final cache = InlineImageCache(maxBytes: 256, maxEntries: 1);
      final first = cache.decode(data(1));
      final big = data(4, length: 300);
      final bytes = cache.decode(big);
      expect(bytes, hasLength(300));
      expect(cache.decode(big), isNot(same(bytes)));
      expect(cache.decode(data(1)), same(first));
      cache.decode(data(2));
      expect(cache.decode(data(1)), isNot(same(first)));
    },
  );

  testWidgets(
    'thumbnail uses physical pixels while the original provider keeps all bytes',
    (tester) async {
      final image = ImagePreviewSource.fromDataUrl(data(1))!;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: Builder(
            builder: (context) {
              final provider = image.thumbnail(context, 84) as ResizeImage;
              expect(provider.policy, ResizeImagePolicy.fit);
              expect(provider.width, 252);
              expect(provider.height, 252);
              expect(provider.allowUpscaling, isFalse);
              expect(provider.imageProvider, image.provider);
              expect(image.provider, isA<MemoryImage>());
              expect((image.provider as MemoryImage).bytes, same(image.bytes));
              return const SizedBox();
            },
          ),
        ),
      );
    },
  );
}
