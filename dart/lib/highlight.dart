/// Syntax highlighting. Languages come from context (file names, commands,
/// code fences), not from guessing at the text. Anything unknown stays plain.
library;

import 'dart:convert';

import 'package:highlight/highlight.dart' show highlight, Node;

import 'text.dart';

/// Longer text stays plain, to keep the view quick.
const maxChars = 200000;

const _files = {
  'py': 'python', 'pyi': 'python', 'js': 'javascript', 'mjs': 'javascript', //
  'cjs': 'javascript', 'jsx': 'javascript', 'ts': 'typescript', //
  'tsx': 'typescript', 'mts': 'typescript', 'dart': 'dart', 'lua': 'lua', //
  'go': 'go', 'rs': 'rust', 'rb': 'ruby', 'java': 'java', 'kt': 'kotlin', //
  'kts': 'kotlin', 'swift': 'swift', 'c': 'cpp', 'h': 'cpp', 'cc': 'cpp', //
  'cpp': 'cpp', 'hpp': 'cpp', 'm': 'objectivec', 'cs': 'cs', 'php': 'php', //
  'sh': 'bash', 'bash': 'bash', 'zsh': 'bash', 'json': 'json', //
  'jsonl': 'json', 'yaml': 'yaml', 'yml': 'yaml', 'toml': 'ini', //
  'ini': 'ini', 'conf': 'ini', 'md': 'markdown', 'mdx': 'markdown', //
  'html': 'xml', 'xml': 'xml', 'svg': 'xml', 'vue': 'xml', 'plist': 'xml', //
  'css': 'css', 'scss': 'scss', 'less': 'less', 'sql': 'sql', //
  'ex': 'elixir', 'exs': 'elixir', 'erl': 'erlang', 'hs': 'haskell', //
  'scala': 'scala', 'clj': 'clojure', 'pl': 'perl', 'r': 'r', //
  'ps1': 'powershell', 'nix': 'nix', 'proto': 'protobuf', //
  'gradle': 'gradle', 'diff': 'diff', 'patch': 'diff', 'vim': 'vim', //
};
const _names = {'dockerfile': 'dockerfile', 'makefile': 'makefile'};
const _aliases = {
  'js': 'javascript', 'ts': 'typescript', 'tsx': 'typescript', //
  'jsx': 'javascript', 'py': 'python', 'rb': 'ruby', 'rs': 'rust', //
  'yml': 'yaml', 'toml': 'ini', 'html': 'xml', 'md': 'markdown', //
  'c': 'cpp', 'c++': 'cpp', 'golang': 'go', 'postgresql': 'sql', //
  'sh': 'bash', 'zsh': 'bash', 'shell': 'bash', 'console': 'bash', //
};

/// Colors by highlight.js class, after GitHub's dark theme.
const _colors = {
  'keyword': 0xFF7B72, 'selector-tag': 0x7EE787, 'title': 0xD2A8FF, //
  'section': 0x79C0FF, 'type': 0xFFA657, 'built_in': 0xFFA657, //
  'class': 0xFFA657, 'string': 0xA5D6FF, 'regexp': 0xA5D6FF, //
  'number': 0x79C0FF, 'literal': 0x79C0FF, 'attr': 0x79C0FF, //
  'attribute': 0x79C0FF, 'variable': 0x79C0FF, 'template-variable': 0x79C0FF, //
  'symbol': 0x79C0FF, 'selector-class': 0x79C0FF, 'selector-id': 0x79C0FF, //
  'comment': 0x8B949E, 'quote': 0x8B949E, 'meta': 0xD2A8FF, //
  'name': 0x7EE787, 'tag': 0x7EE787, 'bullet': 0xF2CC60, //
  'code': 0xA5D6FF, 'link': 0xA5D6FF, 'addition': 0x7EE787, //
  'deletion': 0xFFA198, 'doctag': 0xFF7B72, 'strong': 0xE6EDF3, //
};

String _color(String? name) {
  final c = _colors[name];
  return c == null ? '' : '\x1B[38;2;${c >> 16};${c >> 8 & 255};${c & 255}m';
}

/// The language of a file, or null.
String? ofFile(String? path) {
  if (path == null || path.isEmpty) return null;
  final name = path.split('/').last.toLowerCase();
  return _names[name] ?? _files[name.contains('.') ? name.split('.').last : ''];
}

/// Colors [text]. Each line stands alone and changes only the text color, so
/// that a line can sit on a background.
String colored(String text, String? language) {
  if (language == null || language.isEmpty || text.length > maxChars) {
    return text;
  }
  final List<Node> nodes;
  try {
    nodes =
        highlight.parse(text, language: _aliases[language] ?? language).nodes ??
            [];
  } catch (_) {
    return text; // a language it does not know, or text it cannot read
  }
  final out = StringBuffer(), plain = StringBuffer();
  void visit(Node node, String color) {
    final own = _color(node.className);
    if (own.isNotEmpty) color = own;
    final value = node.value;
    if (value != null) {
      plain.write(value);
      final parts = value.split('\n');
      for (var i = 0; i < parts.length; i++) {
        if (i > 0) out.write('\n');
        out.write(color.isEmpty || parts[i].trim().isEmpty
            ? parts[i]
            : '$color${parts[i]}$plainColor');
      }
    }
    for (final child in node.children ?? const <Node>[]) {
      visit(child, color);
    }
  }

  for (final node in nodes) {
    visit(node, '');
  }
  // Never let the highlighter change the text.
  return plain.toString() == text ? out.toString() : text;
}

final _heredoc = RegExp(r'''<<-?\s*(['"]?)(\w+)\1''');
final _target = RegExp(r'''>>?\s*(['"]?)([^\s'"|&;<>]+)\1''');
const _runners = {
  'python': 'python', 'node': 'javascript', 'bun': 'typescript', //
  'deno': 'typescript', 'ruby': 'ruby', 'lua': 'lua', 'rex do': 'lua', //
  'dart': 'dart', 'psql': 'sql', 'sqlite3': 'sql', 'bash': 'bash', //
  'zsh': 'bash', //
};

String? _heredocLanguage(String before, String after) {
  final file = _target.firstMatch('$before $after')?[2];
  if (file != null && !file.startsWith('/dev/') && ofFile(file) != null) {
    return ofFile(file);
  }
  final last = before.split(RegExp(r'[|;&]+')).last;
  for (final MapEntry(key: word, value: language) in _runners.entries) {
    if (RegExp('(^|[\\s/])$word').hasMatch(last)) return language;
  }
  return null;
}

/// Colors a shell command, with each heredoc in its own language.
String coloredCommand(String text) {
  final out = <String>[], shell = <String>[], lines = text.split('\n');
  void flush() {
    if (shell.isNotEmpty) out.add(colored(shell.join('\n'), 'bash'));
    shell.clear();
  }

  for (var i = 0; i < lines.length; i++) {
    shell.add(lines[i]);
    final m = _heredoc.firstMatch(lines[i]);
    if (m == null) continue;
    final end = lines.indexWhere((l) => l.trim() == m[2], i + 1);
    if (end < 0) continue;
    final language = _heredocLanguage(
        lines[i].substring(0, m.start), lines[i].substring(m.end));
    if (language != null && end > i + 1) {
      flush();
      out
        ..add(colored(lines.sublist(i + 1, end).join('\n'), language))
        ..add('$dim${lines[end]}\x1B[22m');
    } else {
      shell.addAll(lines.sublist(i + 1, end + 1));
    }
    i = end;
  }
  flush();
  return out.join('\n');
}

final _diff = RegExp(r'^(?:diff --git |--- \S.*\n\+\+\+ |Index: )');
final _oneFile = RegExp(
    r'''^(?:cat|head|tail|sed -n|bat)\b[^|;&<>\n]*?([^\s'"|;&<>]+)['"]?$''');

/// The language of a tool's output, or null for plain text.
String? ofOutput(String name, Object? args, String text) {
  final map = args is Map ? args : const {};
  if (name == 'Read') return ofFile(map['file_path']?.toString());
  if (_diff.hasMatch(text)) return 'diff';
  final start = text.trimLeft();
  if ((start.startsWith('{') || start.startsWith('[')) &&
      text.length <= maxChars) {
    try {
      jsonDecode(text);
      return 'json';
    } on FormatException {
      // Not JSON.
    }
  }
  // One plain command that prints one file.
  if (name != 'Bash') return null;
  return ofFile(_oneFile.firstMatch('${map['command'] ?? ''}'.trim())?[1]);
}

/// The language of a tool argument that holds code, or null.
String? ofInput(String name, String key) => switch (key) {
      'code' ||
      'script' ||
      'text' when RegExp('figma|javascript|Workflow').hasMatch(name) =>
        'javascript',
      'code' => 'python',
      'sql' => 'sql',
      'prompt' || 'markdown' => 'markdown',
      _ => null,
    };
