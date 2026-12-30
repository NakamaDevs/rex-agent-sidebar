import 'package:agent_sidebar/selection.dart';
import 'package:agent_sidebar/text.dart';
import 'package:test/test.dart';

String all(List<String> rows, [int columns = 40]) =>
    selectedText(rows, 0, 1 << 30, columns);

void main() {
  test('joins wrapped rows with a space', () {
    final rows = wrap('one two three four five six', '  - ', '    ', 16);
    expect(rows.length, greaterThan(1));
    expect(all(rows), '- one two three four five six');
  });

  test('joins a cut command without losing its spaces', () {
    const command = '    git commit -m "a  b" --quiet  --all && echo done';
    for (var n = 14; n < 40; n++) {
      expect(all(fold(command, n), n), command.trim(), reason: '$n columns');
    }
  });

  test('keeps the indentation of code', () {
    expect(all(['    if a:', '      b()', '    c()']), 'if a:\n  b()\nc()');
  });

  test('leaves out icons and the bar of a request', () {
    const icon = '\u{10EEEE}\u0305\u0305\u{10EEEE}\u0305\u030D';
    expect(all(['$icon Hello', '   you']), 'Hello\nyou');
    expect(all(['$yellow▌ $reset$bold In short$reset', '▌ ', '▌ 1. Go']),
        ' In short\n\n1. Go');
  });

  test('takes only the selected columns, also of wide characters', () {
    expect(selectedText(['ab日本cd'], 2, 3, 40), '日');
    expect(selectedText(['one two', 'three'], 4, 2, 40), 'two\nthr');
  });

  test('marks text, also after a change of color', () {
    expect(marked('ab${red}cd${reset}ef', 1, 4),
        'a\x1B[7mb$red\x1B[7mcd$reset\x1B[7me\x1B[27mf');
  });
}
