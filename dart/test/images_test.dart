import 'dart:io';

import 'package:agent_sidebar/images.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  test('puts a clock on a gray picture of the same size', () {
    final bytes = File('../icons/you.png').readAsBytesSync();
    final before = img.decodePng(bytes)!,
        after = img.decodePng(queuedIcon(bytes)!)!;
    expect((after.width, after.height), (before.width, before.height));
    final old = before.getPixel(20, 72), now = after.getPixel(20, 72);
    expect((now.g - now.r).abs(), lessThan((old.g - old.r).abs()));
    final corner = after.getPixel(102, 69); // the top of the ring
    expect(corner.r, greaterThan(200));
  });

  test('leaves alone what is not a picture',
      () => expect(queuedIcon(File('pubspec.yaml').readAsBytesSync()), isNull));
}
