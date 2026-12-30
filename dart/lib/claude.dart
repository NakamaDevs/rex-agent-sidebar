/// Reads the transcripts of Claude Code. Support for another agent is another
/// class with the same members.
library;

import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'item.dart';
import 'services.dart' show claudeProgram;
import 'text.dart';

typedef Json = Map<String, dynamic>;

class Claude {
  /// Labels of the tool calls by ID, so an output can say whose it is.
  final _calls = <Object?, (String, String, Object?)>{};

  /// Tool calls without a result yet: ID to (name, arguments).
  final pending = <Object?, (String, Object?)>{};

  /// The transcript of the session that Rex would resume in a pane.
  static File? transcript(List<dynamic> resumeRecords) {
    for (final record in resumeRecords.whereType<Map>()) {
      final command = (record['command'] as List? ?? []).cast<Object?>();
      final at = command.indexOf('--resume');
      if (record['program'] != 'claude' || at < 0 || at + 1 >= command.length) {
        continue;
      }
      final root =
          Platform.environment['CLAUDE_CONFIG_DIR'] ?? '${Config.home}/.claude';
      final projects = Directory('$root/projects');
      if (!projects.existsSync()) continue;
      final found = [
        for (final folder in projects.listSync().whereType<Directory>())
          File('${folder.path}/${command[at + 1]}.jsonl')
      ].where((f) => f.existsSync()).toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (found.isEmpty) continue;
      claudeProgram = record['program_path'] as String? ?? claudeProgram;
      return found.first;
    }
    return null;
  }

  static List<Json> _blocks(Json record) {
    final message = record['message'];
    final content = message is Map ? message['content'] : null;
    return content is List ? content.whereType<Json>().toList() : const [];
  }

  static List<String> _images(List<Json> blocks) => [
        for (final b in blocks)
          if (b['type'] == 'image')
            if (b['source'] case {'type': 'base64', 'data': final String data})
              data
      ];

  static final _reminder =
      RegExp(r'<system-reminder.*?</system-reminder>', dotAll: true);

  static final _said =
      RegExp(r'the user said:\s*(.*?)(?:\n\nNote: |$)', dotAll: true);

  /// What a result says about the permission: null, or the words that the
  /// user gave when they denied the call.
  static String? denied(Item result) {
    const start = "The user doesn't want to proceed with this tool use";
    if (!result.failed || !result.text.startsWith(start)) return null;
    final said = _said.firstMatch(result.text);
    return said == null ? '' : said[1]!.trim();
  }

  /// The questions that the agent asks with buttons, as a message.
  static String _questions(Object? args) => [
        for (final q in args is Map && args['questions'] is List
            ? (args['questions'] as List).whereType<Map>()
            : const <Map>[]) ...[
          '${q['question']}',
          for (final o
              in q['options'] is List ? q['options'] as List : const [])
            if (o is Map) '- **${o['label']}:** ${o['description'] ?? ''}',
          '',
        ]
      ].join('\n');

  /// A message that the user sent while Claude worked, as a normal record.
  /// Claude Code stores it as an attachment.
  static Json _unqueued(Json record) {
    final queued = record['attachment'];
    if (record['type'] != 'attachment' ||
        queued is! Json ||
        queued['type'] != 'queued_command') {
      return record;
    }
    return {
      'type': 'user',
      'timestamp': record['timestamp'],
      'isSidechain': record['isSidechain'],
      'isMeta': queued['isMeta'],
      'origin': queued['origin'],
      'message': {'content': queued['prompt']},
    };
  }

  /// The messages in a transcript record.
  Iterable<Item> messages(Json record) sync* {
    record = _unqueued(record);
    if (record['isSidechain'] == true || record['isMeta'] == true) return;
    final when = record['timestamp'] as String?;
    final blocks = _blocks(record);
    if (record['type'] == 'assistant') {
      for (final b in blocks) {
        // Claude Code stores some short progress messages as "thinking"
        // records with text. It shows them like any other message.
        final type = b['type'];
        final text = type == 'text' || type == 'thinking' ? b[type] : null;
        if (text is String && text.trim().isNotEmpty) {
          yield Item(Kind.agent, withKeys(text), when: when);
        } else if (type == 'tool_use' && b['name'] == 'AskUserQuestion') {
          final questions = _questions(b['input']);
          if (questions.isNotEmpty) {
            yield Item(Kind.agent, questions, when: when);
          }
        }
      }
    } else if (record['type'] == 'user') {
      final result = record['toolUseResult'];
      if (result is Map &&
          result['answers'] is Map &&
          result['questions'] is List) {
        final answers = (result['answers'] as Map).values.join('\n');
        if (answers.isNotEmpty) yield Item(Kind.you, answers, when: when);
        return;
      }
      final origin = record['origin'];
      if (origin is! Map || origin['kind'] != 'human') return;
      final message = record['message'];
      final content = message is Map ? message['content'] : null;
      final text = (content is String
              ? content
              : [
                  for (final b in blocks)
                    if (b['type'] == 'text') b['text'] ?? ''
                ].join('\n'))
          .replaceAll(_reminder, '');
      final images = _images(blocks);
      if (text.trim().isNotEmpty || images.isNotEmpty) {
        yield Item(Kind.you, text, when: when, images: images);
      }
    }
  }

  /// The tool calls and outputs in a transcript record.
  Iterable<Item> tools(Json record) sync* {
    if (record['isSidechain'] == true) return;
    if (record['type'] != 'assistant' && record['type'] != 'user') return;
    for (final b in _blocks(record)) {
      final type = b['type'] as String? ?? '';
      if (type.endsWith('tool_use')) {
        final args = b['input'], name = b['name'] as String? ?? 'Tool';
        final about = subject(args).split('/').last;
        final label = oneLine(
            withoutControls(about.isEmpty ? name : '$name ($about)', ' '));
        _calls[b['id']] = (label, name, args);
        if (type == 'tool_use') pending[b['id']] = (name, args);
        yield Item(Kind.call, '',
            id: b['id'],
            when: record['timestamp'] as String?,
            name: name,
            args: args);
      } else if (type.endsWith('tool_result')) {
        pending.remove(b['tool_use_id']);
        final content = b['content'];
        final parts =
            content is List ? content.whereType<Json>().toList() : <Json>[];
        final text = switch (content) {
          final String s => s,
          List _ => parts.map((p) => p['text'] ?? '[${p['type']}]').join('\n'),
          null => '',
          _ => const JsonEncoder.withIndent('  ').convert(content),
        };
        final (label, name, args) =
            _calls[b['tool_use_id']] ?? ('Tool', '', const {});
        yield Item(Kind.result, text,
            id: b['tool_use_id'],
            when: record['timestamp'] as String?,
            name: name,
            args: args,
            label: label,
            failed: b['is_error'] == true,
            images: _images(parts));
      }
    }
  }

  /// What a call says it is about: its description or its file.
  static String subject(Object? args) => args is Map
      ? [args['description'], args['file_path']]
              .whereType<String>()
              .where((s) => s.isNotEmpty)
              .firstOrNull ??
          ''
      : '';
}
