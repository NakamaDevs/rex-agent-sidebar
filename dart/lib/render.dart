/// Turns items into styled lines.
library;

import 'dart:convert';

import 'highlight.dart' as hl;
import 'item.dart';
import 'services.dart' show agentName;
import 'text.dart';

final _question = RegExp(
    '[\\p{L}\\p{N}_]["\'”’)*_»\\]]*\\?+(?=[\\s"\'”’)*_»\\],.;:!]|\$)|？',
    unicode: true);
final _notProse = RegExp(r'`[^`]*`|\]\([^)]*\)|https?://\S+');
final _code = RegExp(r'`([^`]+)`');
final _link = RegExp(r'\[([^\]]+)\]\((https?://[^)\s]+)\)');
final _strong = RegExp(r'\*\*(.+?)\*\*');
final _emphasis = RegExp(
    r'(?<![\p{L}\p{N}_*])\*([^*\s][^*]*)\*(?![\p{L}\p{N}_*])',
    unicode: true);
final _held = RegExp('\x00(\\d+)\x00');
final _heading = RegExp(r'^#{1,6}\s+(.*)', dotAll: true);
final _quote = RegExp(r'^\s*>\s?(.*)', dotAll: true);
final _bullet = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)', dotAll: true);
final _rule = RegExp(r'^:?-+:?$');
final _numbered = RegExp(r'^(\s*\d+)(?:\t|→)(.*)', dotAll: true);
const _shell = {'bash', 'sh', 'zsh', 'shell'};

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec', //
];

/// Image IDs of the icons, by kind.
const iconIds = {Kind.agent: 67, Kind.you: 68, Kind.call: 69, Kind.queued: 70},
    waitingAgent = 71;

/// Answers to a request. Words of the user can follow the second one.
const approved = '✓ Approved', denied = '✗ Denied';

class Renderer {
  Renderer({this.icons = const {}, this.maxLines = 1000, required this.say});

  /// The kinds that have an icon.
  final Set<Kind> icons;

  /// Lines shown for one tool input or output.
  final int maxLines;

  /// Gives a word of the interface in the current language.
  final String Function(String) say;

  /// Whether the message that it draws now still waits for its translation.
  var _waiting = false;

  /// The color of a line that has a question, or no style.
  String _ask(String line) =>
      _question.hasMatch(line.replaceAll(_notProse, 'x')) ? question : '';

  /// Styles inline Markdown. [base] is the style to return to.
  String _inline(String s, [String base = '']) {
    final back = reset + base, held = <String>[];
    String hold(String text) {
      held.add(text);
      return '\x00${held.length - 1}\x00';
    }

    s = s
        .replaceAllMapped(_code, (m) => hold(blue + m[1]! + back))
        .replaceAllMapped(
            _link,
            (m) => '${hold('\x1B]8;;${m[2]}\x1B\\')}$blue${m[1]}$back'
                '${hold('\x1B]8;;\x1B\\')}')
        .replaceAllMapped(_strong, (m) => bold + m[1]! + back)
        .replaceAllMapped(_emphasis, (m) => italic + m[1]! + back);
    for (var i = 0; i < 2; i++) {
      s = s.replaceAllMapped(_held, (m) => held[int.parse(m[1]!)]);
    }
    return base + s + reset;
  }

  static String _trimBars(String s) {
    s = s.trim();
    while (s.startsWith('|')) {
      s = s.substring(1);
    }
    while (s.endsWith('|')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  List<String> _table(List<String> rows, int columns) {
    final raw = [
      for (final r in rows) [for (final c in _trimBars(r).split('|')) c.trim()]
    ].where((r) => !r.every(_rule.hasMatch)).toList();
    if (raw.isEmpty) return [];
    final n = raw.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    final cells = [
      for (final (i, r) in raw.indexed)
        [
          for (var c = 0; c < n; c++)
            c < r.length ? _inline(r[c], i == 0 ? bold : _ask(r[c])) : ''
        ]
    ];
    final wide = [
      for (var c = 0; c < n; c++)
        cells.map((r) => width(r[c])).reduce((a, b) => a > b ? a : b)
    ];
    if (wide.reduce((a, b) => a + b) + 3 * (n - 1) + 2 <= columns) {
      return [
        for (final r in cells)
          '  ${[
            for (var c = 0; c < n; c++) r[c] + ' ' * (wide[c] - width(r[c]))
          ].join(' │ ')}'
      ];
    }
    // Too wide: one "header: value" list for each row.
    return [
      for (final r in cells.skip(1))
        for (var c = 0; c < n; c++)
          ...wrap('${cells[0][c]}: ${r[c]}', c == 0 ? '  - ' : '    ', '    ',
              columns)
    ];
  }

  List<String> markdown(String text, int columns) {
    final out = <String>[], rows = <String>[], code = <String>[];
    var fence = false, language = '';
    void endTable() {
      if (rows.isNotEmpty) out.addAll(_table(rows, columns));
      rows.clear();
    }

    void endCode() {
      if (fence) {
        out.addAll(_body(code.join('\n'),
            language: _shell.contains(language) ? 'command' : language));
      }
      code.clear();
    }

    for (final raw in text.split('\n')) {
      final start = raw.trimLeft();
      if (!fence && start.startsWith('|')) {
        rows.add(raw);
        continue;
      }
      endTable();
      if (start.startsWith('```')) {
        endCode();
        fence = !fence;
        language = start
            .replaceAll('`', ' ')
            .trim()
            .split(RegExp(r'\s+'))
            .first
            .toLowerCase();
      } else if (fence) {
        code.add(raw);
      } else if (start.isEmpty) {
        out.add('');
      } else if (_heading.firstMatch(raw) case final m?) {
        final ask = _ask(raw);
        out.addAll(wrap(
            _inline(m[1]!, ask.isEmpty ? bold : ask), '  ', '  ', columns));
      } else if (_quote.firstMatch(raw) case final m?) {
        final bar = '  $dim▎$reset ', style = italic + _ask(raw);
        out.addAll(wrap(_inline(m[1]!, style), bar, bar + style, columns));
      } else if (_bullet.firstMatch(raw) case final m?) {
        final mark = '-*+'.contains(m[2]!) ? '-' : m[2]!;
        final lead = '  ${m[1]}$mark ';
        out.addAll(
            wrap(_inline(m[3]!, _ask(raw)), lead, ' ' * lead.length, columns));
      } else {
        out.addAll(wrap(_inline(raw.trim(), _ask(raw)), '  ', '  ', columns));
      }
    }
    endTable();
    endCode();
    return out;
  }

  /// Indented lines of tool text. [back] is a background for each line.
  List<String> _body(String text,
      {String? language, String back = '', String mark = ''}) {
    text = clean(text);
    if (text.isEmpty) return [];
    var lines = text.split('\n');
    final extra = lines.length - maxLines;
    if (extra > 0) {
      lines = lines.sublist(0, maxLines);
      text = lines.join('\n');
    }
    if (language != null && language.isNotEmpty) {
      lines = (language == 'command'
              ? hl.coloredCommand(text)
              : hl.colored(text, language))
          .split('\n');
    }
    // \x1B[K carries the background to the edge of the pane.
    return [
      for (final line in lines)
        '    $back$mark$line${back.isEmpty ? '' : '\x1B[K'}$reset',
      if (extra > 0) '    $dim… $extra more lines$reset',
    ];
  }

  /// Output of the Read tool: colors the code, not the line numbers.
  List<String> _readOutput(String text, String? language) {
    final lines = text.split('\n'), rows = <RegExpMatch>[];
    for (final line in lines) {
      final m = _numbered.firstMatch(line);
      if (m == null) break;
      rows.add(m);
    }
    if (rows.isEmpty) return _body(text);
    // The last line keeps empty lines at the end.
    final code =
        _body('${rows.map((m) => m[2]).join('\n')}\n.', language: language);
    final shown = rows.length > maxLines ? maxLines : rows.length;
    return [
      for (var i = 0; i < shown; i++)
        '    $dim${rows[i][1]!.padLeft(5)}$reset  ${code[i].substring(4)}',
      if (rows.length > shown)
        '    $dim… ${rows.length - shown} more lines$reset',
      ..._body(lines.sublist(rows.length).join('\n')),
    ];
  }

  String _result(Item item) {
    final language =
        item.failed ? null : hl.ofOutput(item.name, item.args, item.text);
    final lines = item.name == 'Read' && !item.failed
        ? _readOutput(item.text, language)
        : _body(item.text, language: language);
    // With icons, an output lines up with the text of its call.
    final margin = icons.contains(Kind.call) ? '   ' : '';
    return [
      '${item.failed ? red : dim}  ⎿ ${item.label}'
          '${item.failed ? ' failed' : ' output'}$reset',
      if (lines.isEmpty) '    $dim(empty)$reset' else ...lines,
      if (item.images.isNotEmpty) '    ${_imageLabel(item.images)}',
    ].map((line) => margin + line).join('\n');
  }

  /// A call on one line: when, its name, what it is for, and if it failed.
  String brief(Item item, int columns, {required bool? failed}) {
    final args = item.args is Map ? item.args as Map : {'input': item.args};
    final about = [
      args['description'],
      args['file_path'],
      args['command'],
      ...args.values
    ].whereType<String>().where((text) => text.trim().isNotEmpty).firstOrNull;
    final color = failed == null
        ? yellow
        : failed
            ? red
            : green;
    final end = failed ?? false ? '  $red✗ ${say('failed')}$reset' : '';
    final start =
        '${icons.isEmpty ? '' : '   '}${_stamp(item.when).trimRight()}'
        '  $color●$reset $bold${item.name}$reset  ';
    final room = columns - width(start) - width(end);
    var title = oneLine(withoutControls(about ?? '', ' '));
    if (width(title) > room) {
      final out = StringBuffer();
      var used = 1;
      for (final rune in title.runes) {
        if ((used += runeWidth(rune)) > room) break;
        out.writeCharCode(rune);
      }
      title = '$out…';
    }
    return '$start$dim$title$reset$end';
  }

  String _call(Item item) {
    final given = item.args;
    final args = given is Map ? {...given} : <Object?, Object?>{'input': given};
    final language = hl.ofFile(args['file_path']?.toString());
    final about = ['file_path', 'description']
        .where((k) => args[k] is String && args[k] != '')
        .firstOrNull;
    final title = about == null
        ? ''
        : oneLine(withoutControls(args.remove(about) as String, ' '));
    final out = ['$bold${item.name}$reset${title.isEmpty ? '' : '  $title'}'];
    if (args.containsKey('command')) {
      out.addAll(_body('${args.remove('command')}', language: 'command'));
    }
    if (args.containsKey('old_string')) {
      out
        ..addAll(_body('${args.remove('old_string')}',
            language: language, back: removed, mark: '$red- $plainColor'))
        ..addAll(_body('${args.remove('new_string') ?? ''}',
            language: language, back: added, mark: '$green+ $plainColor'));
    }
    if (item.name == 'Write') {
      out.addAll(_body('${args.remove('content') ?? ''}', language: language));
    }
    for (final MapEntry(:key, :value) in args.entries) {
      final text = value is String
          ? value
          : const JsonEncoder.withIndent('  ').convert(value);
      final lines = _body(text,
          language: value is String ? hl.ofInput(item.name, '$key') : 'json');
      if (text.contains('\n')) {
        out
          ..add('    $dim$key:$reset')
          ..addAll(lines);
      } else {
        out.addAll(
            [for (final l in lines) '    $dim$key: $reset${l.substring(4)}']);
      }
    }
    if (icons.contains(Kind.call)) {
      return _beside(Kind.call, _stamp(item.when), out);
    }
    return '${_stamp(item.when)}$blue● $reset${out.join('\n')}';
  }

  /// Puts the stripe behind a message, to the edge of the pane, with an empty
  /// row above and below.
  static String _stripe(String text) => '\n$text\n'
      .split('\n')
      .map((l) => '$stripeColor\x1B[K'
          '${l.replaceAll(reset, reset + stripeColor)}\x1B[K$reset')
      .join('\n');

  /// One row of an icon, 4 cells wide, in the Kitty placeholder form. The
  /// color carries the image ID, and the accents carry the row and column.
  String _icon(Kind kind, int row) {
    final id = !_waiting
        ? iconIds[kind]
        : kind == Kind.agent
            ? waitingAgent
            : iconIds[Kind.queued];
    const marks = ['\u0305', '\u030D', '\u030E', '\u0310'];
    return '\x1B[38;5;${id}m'
        '${marks.map((m) => '\u{10EEEE}${marks[row]}$m').join()}$plainColor';
  }

  /// Puts an icon left of the time and the first line, and moves the text
  /// right of it.
  String _beside(Kind kind, String head, List<String> lines) => [
        '${_icon(kind, 0)} ${head.replaceFirst('  ', '').trimRight()}',
        '${_icon(kind, 1)} ${lines.first}',
        for (final line in lines.skip(1)) '   $line',
      ].join('\n');

  /// The time of a message, and whether it waits for its translation.
  String _head(Item item) {
    final time = item.kind == Kind.queued
        ? '$dim  ${say('queued')}$reset\n'
        : _stamp(item.when);
    return !_waiting
        ? time
        : '${time.trimRight()}$dim${time.isEmpty ? '  ' : ' · '}${say('translating…')}$reset\n';
  }

  /// The local time, with the date if it is not today.
  static String _stamp(String? when) {
    final at = DateTime.tryParse(when ?? '')?.toLocal();
    if (at == null) return '';
    String two(int n) => '$n'.padLeft(2, '0');
    final now = DateTime.now(), time = '${two(at.hour)}:${two(at.minute)}';
    final today =
        at.year == now.year && at.month == now.month && at.day == now.day;
    return '$dim  ${today ? time : '${_days[at.weekday - 1]} ${two(at.day)} ${_months[at.month - 1]}, $time'}$reset\n';
  }

  String _imageLabel(List<String> images) {
    final count = images.length == 1
        ? say('1 image')
        : say('%d images').replaceFirst('%d', '${images.length}');
    return reset +
        blue +
        say('▣ %s, double-click to view').replaceFirst('%s', count) +
        reset;
  }

  /// What the user answered to a request, when, and what they said.
  List<String> _answer(Item item, int columns) {
    final at = _stamp(item.when).trimRight();
    final yes = item.answer == approved;
    final said = yes ? '' : item.answer.substring(denied.length).trim();
    return [
      '$bold${yes ? green : red}${say(yes ? approved : denied)}$reset$at',
      if (said.isNotEmpty) ...wrap(oneLine(said), '  ', '  ', columns),
    ];
  }

  /// The lines of [item], without an empty line at the end. While it is
  /// [waiting] for its translation it looks quiet, as a queued message.
  List<String> render(Item item, int columns, {bool waiting = false}) {
    _waiting = waiting;
    return _render(item, columns).split('\n');
  }

  String _render(Item item, int columns) {
    if (item.kind == Kind.call) return _call(item);
    if (item.kind == Kind.result) return _result(item);
    final text = withoutControls(item.text.replaceAll('\t', '    ')).trim();
    final icon = icons.contains(item.kind);
    // With an icon, the text starts 3 columns further right.
    if (icon) columns = columns - 3 < 20 ? 20 : columns - 3;
    switch (item.kind) {
      case Kind.note:
        return '$yellow● $text$reset';
      case Kind.queued: // quiet, until the agent reads it
        final lines = <String>[], style = dim + italic;
        for (final line in text.split('\n')) {
          lines.addAll(wrap(
              line.trim(),
              lines.isNotEmpty
                  ? '  $style'
                  : icon
                      ? style
                      : '$yellow◷$reset $style',
              '  $style',
              columns));
        }
        return icon
            ? _beside(item.kind, _head(item),
                [for (final line in lines) '$line$reset'])
            : _head(item) +
                [for (final line in lines) '$line$reset'].join('\n');
      case Kind.you:
        var lines = <String>[];
        for (final line in text.split('\n')) {
          lines.addAll(
              wrap(line.trim(), lines.isEmpty ? '❯ ' : '  ', '  ', columns));
        }
        if (icon) lines[0] = lines[0].substring(2);
        lines = [for (final line in lines) '$dim$line$reset'];
        if (item.images.isNotEmpty) lines.add('  ${_imageLabel(item.images)}');
        return icon
            ? _beside(item.kind, _head(item), lines)
            : _head(item) + lines.join('\n');
      case Kind.approval: // what the agent asks to run, in plain words
        final cut = text.indexOf('\n');
        final head = cut < 0 ? text : text.substring(0, cut);
        final rest = cut < 0 ? '' : text.substring(cut + 1).trim();
        return [
          ...wrap(
              _inline(
                  say('Claude asks to: ').replaceFirst('Claude', agentName) +
                      head,
                  bold + yellow),
              '',
              '',
              columns - 2),
          if (rest.isNotEmpty) '',
          if (rest.isNotEmpty)
            for (final line in markdown(rest, columns))
              line.startsWith('  ') ? line.substring(2) : line,
          if (item.answer.isNotEmpty) ...[
            if (rest.isNotEmpty) '',
            ..._answer(item, columns - 2),
          ],
          if (_waiting) '$dim${say('translating…')}$reset',
        ].map((line) => '$yellow▌ $reset$line').join('\n');
      default:
        var lines = markdown(text, columns);
        // The icon or a dot takes the place of the first margin.
        if (lines[0].startsWith('  ')) lines[0] = lines[0].substring(2);
        if (_waiting) {
          const quiet = '$dim$italic';
          lines = [
            for (final line in lines)
              '$quiet${line.replaceAll(reset, '$reset$quiet')}$reset'
          ];
        }
        final shown = icon
            ? _beside(item.kind, _head(item), lines)
            : '${_head(item)}● ${lines.join('\n')}';
        return item.striped ? _stripe(shown) : shown;
    }
  }
}
