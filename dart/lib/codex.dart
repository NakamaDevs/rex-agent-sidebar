/// Reads the transcripts of Codex. It gives each record the form that Claude
/// Code uses, so that the rest of the sidebar needs to know only one.
library;

import 'dart:convert';
import 'dart:io';

import 'claude.dart' show Json;

class Codex {
  /// Code that Codex runs now, by the ID of its call. It can ask for several
  /// permissions.
  final _running = <Object?, String>{};
  final _questions = <Object?, Object?>{};

  /// The code that runs now, for the explanation of a request.
  String get running => _running.values.join('\n');

  static final _file = RegExp(r'/rollout-[^/]+\.jsonl$');
  static final _tops = <String, bool>{};

  /// The transcript that the program with this process ID writes. Codex keeps
  /// the file open. Its helpers have files too, which are left out.
  static Future<File?> transcript(int pid) async {
    final paths = <String>{};
    try {
      final links = Directory('/proc/$pid/fd');
      if (links.existsSync()) {
        for (final link in links.listSync().whereType<Link>()) {
          paths.add(link.targetSync());
        }
      } else {
        final r = await Process.run(
                'lsof', ['-a', '-p', '$pid', '-d', '0-9999', '-Fn'],
                stdoutEncoding: const Utf8Codec(allowMalformed: true))
            .timeout(const Duration(seconds: 10));
        for (final line in (r.stdout as String).split('\n')) {
          if (line.startsWith('n')) paths.add(line.substring(1));
        }
      }
    } catch (_) {
      return null;
    }
    final files = [
      for (final path in paths)
        if (_file.hasMatch(path) && File(path).existsSync() && _isTop(path))
          File(path)
    ]..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files.firstOrNull;
  }

  static bool _isTop(String path) {
    if (_tops[path] case final known?) return known;
    final meta = _meta(File(path));
    if (meta == null) return false; // not written yet
    return _tops[path] =
        meta['source'] is! Map && meta['parent_thread_id'] == null;
  }

  /// Whether [file] is a transcript of Codex.
  static bool wrote(File file) => _meta(file) != null;

  /// The first record says what the session is.
  static Json? _meta(File file) {
    try {
      final input = file.openSync();
      try {
        final bytes = <int>[];
        while (true) {
          final part = input.readSync(1 << 16);
          final end = part.indexOf(10);
          bytes.addAll(end < 0 ? part : part.sublist(0, end));
          if (end >= 0) break;
          if (part.isEmpty || bytes.length > 1 << 24) return null;
        }
        final record = jsonDecode(utf8.decode(bytes, allowMalformed: true));
        return record is Map && record['type'] == 'session_meta'
            ? record['payload'] as Json?
            : null;
      } finally {
        input.closeSync();
      }
    } catch (_) {
      return null;
    }
  }

  static Json _agent(Object? when, List<Json> blocks) => {
        'type': 'assistant',
        'timestamp': when,
        'message': {'content': blocks}
      };

  static Json _user(Object? when, List<Json> blocks, [Json more = const {}]) =>
      {
        'type': 'user',
        'timestamp': when,
        'message': {'content': blocks},
        ...more
      };

  /// [record] as the records of Claude Code that say the same.
  List<Json> convert(Json record) {
    final data = record['payload'], when = record['timestamp'];
    if (data is! Json) return const [];
    switch ((record['type'], data['type'])) {
      case ('event_msg', 'item_completed'):
        final item = data['item'], start = data['started_at_ms'];
        return item is Json
            ? _item(
                item,
                when,
                start is int
                    ? DateTime.fromMillisecondsSinceEpoch(start, isUtc: true)
                        .toIso8601String()
                    : when)
            : const [];
      case ('event_msg', 'turn_aborted'):
        _running.clear();
        return [
          {'type': 'denied', 'timestamp': when}
        ];
      case ('response_item', 'custom_tool_call'):
        _running[data['call_id']] = '${data['input'] ?? ''}';
      case ('response_item', 'custom_tool_call_output'):
        _running.remove(data['call_id']);
      case ('response_item', 'function_call')
          when '${data['name']}'.startsWith('request_user_input'):
        final Object? args;
        try {
          args = jsonDecode('${data['arguments']}');
        } on FormatException {
          return const [];
        }
        if (args is! Map || args['questions'] is! List) return const [];
        final questions = [
          for (final q in (args['questions'] as List).whereType<Map>())
            {
              'question': q['question'] ?? q['title'] ?? '',
              'options': [
                for (final o
                    in q['options'] is List ? q['options'] as List : const [])
                  if (o is Map) o else {'label': o}
              ]
            }
        ];
        _questions[data['call_id']] = questions;
        return [
          _agent(when, [
            {
              'type': 'tool_use',
              'id': data['call_id'],
              'name': 'AskUserQuestion',
              'input': {'questions': questions}
            }
          ])
        ];
      case ('response_item', 'function_call_output')
          when _questions.containsKey(data['call_id']):
        final output = data['output'];
        Object? answers;
        try {
          answers = jsonDecode('$output');
        } on FormatException {
          // Not answered.
        }
        answers = answers is Map ? answers['answers'] : null;
        return [
          _user(when, [
            {
              'type': 'tool_result',
              'tool_use_id': data['call_id'],
              'content': output is String ? output : jsonEncode(output)
            }
          ], {
            if (answers is Map)
              'toolUseResult': {
                'questions': _questions.remove(data['call_id']),
                'answers': {
                  for (final MapEntry(:key, :value) in answers.entries)
                    '$key': value is Map && value['answers'] is List
                        ? (value['answers'] as List).join(', ')
                        : '$value'
                }
              }
          })
        ];
    }
    return const [];
  }

  static String _texts(Object? content) => content is List
      ? [
          for (final part in content)
            if (part is Map) part['text'] ?? '[${part['type']}]'
        ].join('\n')
      : '';

  static List<Json> _item(Json item, Object? when, Object? start) {
    final id = item['id'], content = item['content'];

    /// A call, and its output below it.
    List<Json> tool(Object id, String name, Object? args, String? output,
            bool failed) =>
        [
          _agent(start, [
            {'type': 'tool_use', 'id': id, 'name': name, 'input': args}
          ]),
          if (output != null)
            _user(when, [
              {
                'type': 'tool_result',
                'tool_use_id': id,
                'content': output,
                'is_error': failed
              }
            ])
        ];

    final status = item['status'];
    final declined = status == 'declined';
    const refused = "The user doesn't want to proceed with this tool use.";
    switch (item['type']) {
      case 'UserMessage':
        return [
          _user(when, [
            for (final part
                in content is List ? content.whereType<Map>() : const <Map>[])
              if (part['type'] == 'text')
                {'type': 'text', 'text': '${part['text'] ?? ''}'}
              else if (_picture(part) case final data?)
                {
                  'type': 'image',
                  'source': {'type': 'base64', 'data': data}
                }
          ], {
            'origin': {'kind': 'human'}
          })
        ];
      case 'AgentMessage':
        return [
          _agent(when, [
            {'type': 'text', 'text': _texts(content)}
          ])
        ];
      case 'CommandExecution':
        final command = item['command'];
        final parts = command is List ? command.cast<Object?>() : [command];
        final code = item['exit_code'];
        return tool(
            id,
            'Bash',
            {
              'command': parts.length == 3 &&
                      '${parts[1]}'.startsWith('-') &&
                      '${parts[1]}'.endsWith('c')
                  ? '${parts[2]}'
                  : parts.join(' ')
            },
            declined ? refused : '${item['aggregated_output'] ?? ''}',
            declined || status == 'failed' || code is int && code != 0);
      case 'FileChange':
        final changes = item['changes'];
        final failed = status != 'completed';
        final said = ['${item['stdout'] ?? ''}', '${item['stderr'] ?? ''}']
            .where((s) => s.trim().isNotEmpty)
            .join('\n');
        return [
          if (changes is Map)
            for (final (i, MapEntry(key: path, value: change))
                in changes.entries.indexed)
              if (change is Map)
                ...tool(
                    '$id:$i',
                    switch (change['type']) {
                      'add' => 'Write',
                      'delete' => 'Delete',
                      _ => 'Edit'
                    },
                    {
                      'file_path': path,
                      if (change['type'] == 'add')
                        'content': '${change['content'] ?? ''}',
                      if (change['unified_diff'] case final String diff)
                        ..._sides(diff),
                      if (change['move_path'] != null)
                        'move_to': '${change['move_path']}',
                    },
                    declined ? refused : said,
                    failed)
        ];
      case 'McpToolCall':
        final result = item['result'], error = item['error'];
        final output = error != null
            ? (error is Map
                ? '${error['message'] ?? jsonEncode(error)}'
                : '$error')
            : result is Map
                ? (result['content'] is List
                    ? _texts(result['content'])
                    : jsonEncode(result))
                : '${result ?? ''}';
        return tool(
            id,
            '${item['appName'] ?? item['server']}: ${item['actionName'] ?? item['tool']}'
                .replaceAll('_', ' '),
            item['arguments'],
            output,
            error != null ||
                status == 'failed' ||
                result is Map && result['isError'] == true);
      case 'Reasoning' || 'ContextCompaction' || 'HookPrompt' || null:
        return const [];
      default:
        return tool(
            id,
            '${item['type']}',
            {
              for (final MapEntry(:key, :value) in item.entries)
                if (!const {'id', 'type', 'status'}.contains(key) &&
                    value != null)
                  key: value
            },
            null,
            false);
    }
  }

  /// The removed and the added lines of a diff.
  static Json _sides(String diff) {
    final sides = {'-': <String>[], '+': <String>[]};
    var hunks = 0;
    for (final line in diff.split('\n')) {
      if (line.startsWith('@@') && hunks++ > 0) {
        for (final side in sides.values) {
          if (side.isNotEmpty) side.add('…');
        }
      } else if (hunks > 0 && line.isNotEmpty) {
        sides[line[0]]?.add(line.substring(1));
      }
    }
    return {
      'old_string': sides['-']!.join('\n'),
      'new_string': sides['+']!.join('\n')
    };
  }

  static String? _picture(Map part) {
    final url = part['image_url'] ?? part['url'], path = part['path'];
    if (url is String && url.startsWith('data:') && url.contains(',')) {
      return url.substring(url.indexOf(',') + 1);
    }
    if (path is! String) return null;
    try {
      final file = File(path);
      return file.lengthSync() > 20 << 20
          ? null
          : base64Encode(file.readAsBytesSync());
    } on FileSystemException {
      return null; // it is gone
    }
  }
}
