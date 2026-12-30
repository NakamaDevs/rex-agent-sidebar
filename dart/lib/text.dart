/// Styled terminal text: colors, width, wrapping and folding.
library;

const reset = '\x1B[0m', bold = '\x1B[1m', dim = '\x1B[2m', italic = '\x1B[3m';
const blue = '\x1B[38;5;75m', yellow = '\x1B[33m';
const red = '\x1B[31m', green = '\x1B[32m', plainColor = '\x1B[39m';

/// A line of the agent's that has a question.
const question = '\x1B[1;38;5;220m';

/// The background of every other message.
const stripeColor = '\x1B[48;2;28;38;54m';
const removed = '\x1B[48;2;67;24;28m', added = '\x1B[48;2;18;52;33m';

final _escape = RegExp('\x1B\\[[0-9;]*m|\x1B\\]8;;[^\x1B]*\x1B\\\\');
final _ansi =
    RegExp('\x1B\\[[0-?]*[ -/]*[@-~]|\x1B\\][^\x07\x1B]*(?:\x07|\x1B\\\\)');
final _control = RegExp('[\x00-\x08\x0B-\x1F\x7F-\x9F]');
// Chinese and Japanese have no spaces, so a line can end after any character,
// but not before a closing mark or after an opening one.
const _han = r'\u2E80-\u9FFF\uF900-\uFAFF\uFE30-\uFE4F\uFF00-\uFFEF',
    _opens = '「『（［｛〈《【〔';
const _closes = '、。，．・：；？！」』）］｝〉》】〕ー々…‥ぁぃぅぇぉっゃゅょァィゥェォッャュョ';
final _token = RegExp('\x1B\\[[0-9;]*m|\x1B\\]8;;[^\x1B]*\x1B\\\\|\\s+'
    '|[$_opens]*[$_han][$_closes]*|[^\\s\x1B$_han]+[$_closes]*');
final _piece =
    RegExp('\x1B\\[[0-9;]*[mK]|\x1B\\]8;;[^\x1B]*\x1B\\\\|[^\x1B]+|\x1B');

const _zero = [
  0x0300, 0x036F, 0x0483, 0x0489, 0x0591, 0x05BD, 0x0610, 0x061A, //
  0x064B, 0x065F, 0x06D6, 0x06DC, 0x06DF, 0x06E4, 0x1AB0, 0x1AFF, //
  0x1DC0, 0x1DFF, 0x200B, 0x200D, 0x20D0, 0x20FF, 0xFE00, 0xFE0F, //
  0xFE20, 0xFE2F,
];
const _wide = [
  0x1100, 0x115F, 0x231A, 0x231B, 0x2329, 0x232A, 0x23E9, 0x23EC, //
  0x23F0, 0x23F0, 0x23F3, 0x23F3, 0x25FD, 0x25FE, 0x2614, 0x2615, //
  0x2648, 0x2653, 0x267F, 0x267F, 0x2693, 0x2693, 0x26A1, 0x26A1, //
  0x26AA, 0x26AB, 0x26BD, 0x26BE, 0x26C4, 0x26C5, 0x26CE, 0x26CE, //
  0x26D4, 0x26D4, 0x26EA, 0x26EA, 0x26F2, 0x26F3, 0x26F5, 0x26F5, //
  0x26FA, 0x26FA, 0x26FD, 0x26FD, 0x2705, 0x2705, 0x270A, 0x270B, //
  0x2728, 0x2728, 0x274C, 0x274C, 0x274E, 0x274E, 0x2753, 0x2755, //
  0x2757, 0x2757, 0x2795, 0x2797, 0x27B0, 0x27B0, 0x27BF, 0x27BF, //
  0x2B1B, 0x2B1C, 0x2B50, 0x2B50, 0x2B55, 0x2B55, 0x2E80, 0x303E, //
  0x3041, 0x4DBF, 0x4E00, 0xA4CF, 0xA960, 0xA97F, 0xAC00, 0xD7A3, //
  0xF900, 0xFAFF, 0xFE10, 0xFE19, 0xFE30, 0xFE6F, 0xFF00, 0xFF60, //
  0xFFE0, 0xFFE6, 0x1F004, 0x1F004, 0x1F0CF, 0x1F0CF, //
  0x1F18E, 0x1F18E, 0x1F191, 0x1F19A, 0x1F200, 0x1F320, //
  0x1F32D, 0x1F335, 0x1F337, 0x1F37C, 0x1F37E, 0x1F393, //
  0x1F3A0, 0x1F3CA, 0x1F3CF, 0x1F3D3, 0x1F3E0, 0x1F3F0, //
  0x1F3F4, 0x1F3F4, 0x1F3F8, 0x1F43E, 0x1F440, 0x1F440, //
  0x1F442, 0x1F4FC, 0x1F4FF, 0x1F53D, 0x1F54B, 0x1F54E, //
  0x1F550, 0x1F567, 0x1F57A, 0x1F57A, 0x1F595, 0x1F596, //
  0x1F5A4, 0x1F5A4, 0x1F5FB, 0x1F64F, 0x1F680, 0x1F6C5, //
  0x1F6CC, 0x1F6CC, 0x1F6D0, 0x1F6D2, 0x1F6D5, 0x1F6D7, //
  0x1F6DC, 0x1F6DF, 0x1F6EB, 0x1F6EC, 0x1F6F4, 0x1F6FC, //
  0x1F7E0, 0x1F7EB, 0x1F90C, 0x1F93A, 0x1F93C, 0x1F945, //
  0x1F947, 0x1F9FF, 0x1FA70, 0x1FAFF, 0x20000, 0x3FFFD,
];

bool _within(List<int> ranges, int rune) {
  for (var i = 0; i < ranges.length; i += 2) {
    if (rune < ranges[i]) return false;
    if (rune <= ranges[i + 1]) return true;
  }
  return false;
}

int runeWidth(int rune) => rune < 0x300
    ? 1
    : _within(_zero, rune)
        ? 0
        : _within(_wide, rune)
            ? 2
            : 1;

bool isAscii(String s) {
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) > 126) return false;
  }
  return true;
}

/// Columns that [s] takes, without its escape sequences.
int width(String s) {
  if (s.contains('\x1B')) s = s.replaceAll(_escape, '');
  if (isAscii(s)) return s.length;
  return s.runes.fold(0, (n, rune) => n + runeWidth(rune));
}

/// [text] without escape sequences and control characters.
String clean(String text) => text
    .replaceAll(_ansi, '')
    .replaceAll('\t', '    ')
    .replaceAll(_control, '')
    .trimRight();

String withoutControls(String text, [String by = '']) =>
    text.replaceAll(_control, by);

const _aKey = r'<kbd>([^<`\n]*)</kbd>';
final _key = RegExp(_aKey);
final _keys = RegExp(r'```.*?(?:```|$)|`[^`\n]*`|(?:' '$_aKey' r' *)*' '$_aKey',
    dotAll: true);

/// Markdown with the HTML of keys, such as <kbd>q</kbd>, as `code`. So it
/// looks like a key, and a translator leaves it as it is. Keys in a row make
/// one. Code itself does not change.
String withKeys(String markdown) => markdown.replaceAllMapped(
    _keys,
    (m) => m[0]!.startsWith('`')
        ? m[0]!
        : '`${_key.allMatches(m[0]!).map((k) => k[1]!.trim()).join(' ')}`');

/// [text] on one line, with single spaces.
String oneLine(String text) =>
    text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');

/// At the end of a row that goes on in the next one: after a space, in the
/// middle of a word, or between two characters that need no space. Terminals
/// ignore them. Selected text needs them.
const atSpace = '\x1B[900m', inWord = '\x1B[901m', noSpace = '\x1B[902m';

const _linkEnd = '\x1B]8;;\x1B\\';

/// Wraps styled text at spaces. Escape sequences take no space. Each line
/// stands alone, so a style or a link that goes on is opened again.
List<String> wrap(String text, String first, String rest, int columns) {
  final lines = <String>[];
  final line = StringBuffer(first);
  var used = width(first), empty = true, spaced = false, link = '';
  var style = _escape
      .allMatches(first.substring(first.lastIndexOf(reset) + 1))
      .map((m) => m[0])
      .where((e) => e != reset)
      .join();
  for (final m in _token.allMatches(text)) {
    final token = m[0]!;
    if (token.startsWith('\x1B')) {
      line.write(token);
      if (token.startsWith('\x1B]')) {
        link = token == _linkEnd ? '' : token;
      } else {
        style = token == reset ? '' : style + token;
      }
    } else if (token.trim().isEmpty) {
      spaced = true;
      if (!empty && used < columns) {
        line.write(' ');
        used++;
      }
    } else {
      final w = width(token);
      if (!empty && used + w > columns) {
        if (link.isNotEmpty) line.write(_linkEnd);
        if (style.isNotEmpty) line.write(reset);
        lines.add('$line${spaced ? atSpace : noSpace}');
        line
          ..clear()
          ..write(rest + style + link);
        used = width(rest);
      }
      // fold() cuts a word that is longer than the line.
      line.write(token);
      used += w;
      empty = spaced = false;
    }
  }
  return lines..add(line.toString());
}

final _background = RegExp('\x1B\\[48;[0-9;]*m');

final _margin = RegExp('^(?:\x1B\\[[0-9;]*[mK])*( *)');

/// Cuts a styled line into rows that fit, keeping its style and margin.
List<String> fold(String line, int columns) {
  if (line.length <= columns && !line.contains('\x1B') && isAscii(line)) {
    return [line];
  }
  final fill = line.contains('\x1B[K');
  // The text is right of an icon, which takes 4 cells and a space.
  var margin =
      line.contains('\u{10EEEE}') ? 5 : _margin.firstMatch(line)![1]!.length;
  if (margin > columns ~/ 3) margin = 0;
  final rows = <(String, int)>[];
  var row = StringBuffer(), used = 0, style = '';
  for (final m in _piece.allMatches(line)) {
    final piece = m[0]!;
    if (piece.startsWith('\x1B')) {
      if (piece.endsWith('K')) continue;
      row.write(piece);
      if (piece.endsWith('m')) style = piece == reset ? '' : style + piece;
      continue;
    }
    if (used + piece.length <= columns && isAscii(piece)) {
      row.write(piece);
      used += piece.length;
      continue;
    }
    for (final rune in piece.runes) {
      final w = runeWidth(rune);
      if (used + w > columns) {
        rows.add(('$row$inWord', used));
        row = StringBuffer(
            (_background.allMatches(style).lastOrNull?[0] ?? '') +
                ' ' * margin +
                style);
        used = margin;
      }
      row.writeCharCode(rune);
      used += w;
    }
  }
  rows.add((row.toString(), used));
  if (!fill) return [for (final (text, _) in rows) text + reset];
  // Carry the background of the line to the edge of the pane.
  final back = _background.firstMatch(line)?[0] ?? '';
  return [
    for (final (text, n) in rows)
      text + reset + (n < columns ? '$back\x1B[K$reset' : '')
  ];
}
