import 'package:agent_sidebar/claude.dart';
import 'package:agent_sidebar/item.dart';
import 'package:agent_sidebar/render.dart';
import 'package:agent_sidebar/selection.dart';
import 'package:agent_sidebar/text.dart';
import 'package:test/test.dart';

String plain(String s) =>
    s.replaceAll(RegExp('\x1B\\[[0-9;]*[mK]|\x1B\\]8;;[^\x1B]*\x1B\\\\'), '');

void main() {
  final renderer = Renderer(say: (s) => s);
  List<String> show(Item item, [int columns = 40]) =>
      renderer.render(item, columns);

  test('a question keeps its color on every line', () {
    final lines = show(Item(Kind.agent,
        'Do you approve that I merge the three pull requests and deploy them?'));
    expect(lines.length, greaterThan(1));
    expect(lines, everyElement(contains(question)));
  });

  test('keys look like code, but code stays as it is', () {
    expect(
        withKeys(
            'Press <kbd>q</kbd><kbd>q</kbd> <kbd>q</kbd> or <kbd>Esc</kbd>.'),
        'Press `q q q` or `Esc`.');
    for (final code in [
      'Write `<kbd>q</kbd>`.',
      '```html\n<kbd>q</kbd>\n```',
      'a < b'
    ]) {
      expect(withKeys(code), code);
    }
  });

  test('wrap fits and loses no words', () {
    final text = List.generate(60, (i) => 'word$i').join(' ');
    final lines = wrap(text, '  ', '  ', 30);
    expect(lines.map(width), everyElement(lessThanOrEqualTo(30)));
    expect(lines.map((l) => l.replaceAll(atSpace, '').trim()).join(' '), text);
  });

  test('fold keeps the margin, the style and all the text', () {
    final rows = fold('    ${blue}abcdefghijklmnopqrstuvwxyz$reset', 16);
    expect(rows.map(plain), ['    abcdefghijkl', '    mnopqrstuvwx', '    yz']);
    expect(rows, everyElement(contains(blue)));
  });

  test('wide characters take two columns', () {
    expect(width('日本語'), 6);
    expect(fold('日本語日本語', 5).map(plain), ['日本', '語日', '本語']);
  });

  test('output keeps the unusual line separators of a file', () {
    final lines = show(Item(Kind.result, '1\tone\u2028two', name: 'Read'));
    expect(lines.map(plain).join('\n'), contains('one\u2028two'));
  });

  test('an item from an older sidebar can be read', () {
    final item = Item.fromJson({'kind': 'agent', 'text': 'Hello'});
    expect((item.text, item.answer, item.images.length), ('Hello', '', 0));
  });

  test('a denied call shows what the user said', () {
    final claude = Claude();
    final calls = claude.tools({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 'a',
            'name': 'Bash',
            'input': {'command': 'x'}
          }
        ]
      }
    }).toList();
    expect(calls.single.kind, Kind.call);
    expect(claude.pending, contains('a'));
    final result = claude.tools({
      'type': 'user',
      'message': {
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'a',
            'is_error': true,
            'content': "The user doesn't want to proceed with this tool use. "
                'To tell you how to proceed, the user said:\nuse main',
          }
        ]
      }
    }).single;
    expect(Claude.denied(result), 'use main');
    expect(claude.pending, isEmpty);
    final request = Item(Kind.approval, 'Push', answer: '$denied use main');
    expect(show(request).map(plain).join('\n'), contains('✗ Denied'));
  });

  test('escape sequences in output cannot reach the terminal', () {
    final lines = show(Item(Kind.result, 'a\x1B]0;title\x07b\x1B[2Jc\x9Bd'));
    expect(lines.map(plain).join(), contains('abcd'));
  });

  test('Japanese wraps at the margin, and not before a closing mark', () {
    const text = 'Rexは底をパネルの縁まで伸ばします。次に「背景」を直します。';
    for (var columns = 14; columns < 40; columns++) {
      final rows = wrap(text, '  - ', '    ', columns);
      for (final row in rows) {
        expect(width(row), lessThanOrEqualTo(columns));
        expect(plain(row).trimLeft(), isNot(matches('^[。」]')));
      }
      expect(rows.skip(1).map(plain), everyElement(startsWith('    ')));
      expect(selectedText(rows, 0, columns, columns), '- $text');
    }
  });

  test('fold keeps the background in the margin, and clears an icon', () {
    expect(fold('  ${stripeColor}abcdefghijkl', 9)[1],
        startsWith('$stripeColor  '));
    expect(
        plain(fold(
            '\u{10EEEE}\u{10EEEE}\u{10EEEE}\u{10EEEE} ${'x' * 30}', 20)[1]),
        startsWith('     x'));
  });
}
