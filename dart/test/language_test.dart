import 'dart:io';

import 'package:agent_sidebar/app.dart';
import 'package:agent_sidebar/config.dart';
import 'package:agent_sidebar/item.dart';
import 'package:agent_sidebar/render.dart';
import 'package:agent_sidebar/selection.dart';
import 'package:agent_sidebar/text.dart';
import 'package:test/test.dart';

void main() {
  late Directory data;
  setUp(() => data = Directory.systemTemp.createTempSync());
  tearDown(() => data.deleteSync(recursive: true));
  Config config([Map<String, dynamic> more = const {}]) =>
      Config({'data': data.path, 'language': 'es', ...more});

  test('offers the first language, then the others', () {
    expect(config().choices.take(3), ['es', 'en', 'pt']);
    expect(
        config({
          'languages': ['en', 'ja']
        }).choices,
        ['es', 'en', 'ja']);
    expect(config({'languages': false}).choices, isEmpty);
  });

  test('keeps the language, and reads the empty file of old versions', () {
    expect(Language(config()).on, isFalse);
    File('${data.path}/translate').createSync();
    expect(Language(config()).code, 'es');
    Language(config()).choose('en');
    expect(Language(config()).code, 'en');
    expect(
        Language(config({
          'languages': ['fr']
        })).on,
        isFalse);
    Language(config()).choose('');
    expect(Language(config()).on, isFalse);
  });

  test('a stripe has an empty row above and below, which is not copied', () {
    final rows = Renderer(icons: const {}, say: (text) => text)
        .render(Item(Kind.agent, 'One', striped: true), 20);
    expect([rows.first, rows.last], everyElement(contains(stripeColor)));
    expect(selectedText(rows, 0, 20, 20), '● One');
  });
}
