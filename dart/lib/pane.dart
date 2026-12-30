/// Types into the pane of the agent, only when the user asks for it.
///
/// Each function first looks at the pane again, because it can have changed
/// since the sidebar last did. It sends nothing if something is not as it
/// should be, and returns the reason. Null means that it was sent.
library;

import 'dart:convert';
import 'dart:io';

import 'explain.dart';
import 'services.dart';

const _notRunning = '✗ Claude is not running in its pane.';
const _behind = '✗ Another program is open in the pane of Claude.';
const _asks = '✗ Claude waits for an answer first.';
const _draft =
    '✗ There is a draft in the pane of Claude. Send it or delete it first.';
const _noInput = '✗ The pane of Claude does not show its input now.';
const _changed = '✗ The request is no longer the same. Look at it again.';
const _failed = '✗ Rex could not send it.';

/// What a pane shows as the input of the agent.
enum Input { empty, draft, none }

final _part = RegExp(
    r'\x1B\[([0-9;:]*)([A-Za-z])|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)|\x1B.|[^\x1B]+');

/// The text of a styled row, and what is left of it without the dim text.
(String, String) _bright(String row) {
  final all = StringBuffer(), bright = StringBuffer();
  var faint = false;
  for (final m in _part.allMatches(row)) {
    if (m[2] == 'm') {
      final codes = m[1]!.split(';');
      for (var i = 0; i < codes.length; i++) {
        final code = codes[i];
        if (code == '38' || code == '48') {
          i += i + 1 < codes.length && codes[i + 1] == '2' ? 4 : 2; // a color
        } else if (code == '2') {
          faint = true;
        } else if (code == '' || code == '0' || code == '22') {
          faint = false;
        }
      }
    } else {
      final text = m[2] == 'C'
          ? ' ' * (int.tryParse(m[1]!) ?? 1)
          : m[0]!.startsWith('\x1B')
              ? ''
              : m[0]!;
      all.write(text);
      if (!faint) bright.write(text);
    }
  }
  return ('$all', '$bright');
}

/// Reads the input at the end of a screen, given with its styles. The example
/// that an empty input shows is dim. A draft is not.
Input inputOn(String screen) {
  final rows = [
    for (final row in screen.replaceAll('\r', '').split('\n')) _bright(row)
  ];
  final at = rows.lastIndexWhere(
      (r) => r.$1.startsWith('❯\u00A0') || r.$1.startsWith('› '));
  if (at < 0) return Input.none;
  bool blank(String s) => s.replaceAll('\u00A0', ' ').trim().isEmpty;
  if (!blank(rows[at].$2.replaceFirst(RegExp('^[❯›]'), ''))) return Input.draft;
  if (rows[at].$1.startsWith('›')) return Input.empty;
  // The input of Claude Code ends at a line.
  for (final (all, bright) in rows.skip(at + 1)) {
    if (all.startsWith('───')) return Input.empty;
    if (!blank(bright)) return Input.draft;
  }
  return Input.none;
}

final _yes = {
  false: RegExp(r'^\s*❯?\s*1\. Yes\s*$', multiLine: true),
  true: RegExp(r'^\s*›?\s*1\. Yes, proceed \(y\)\s*$', multiLine: true),
};

/// Whether a screen asks for a simple yes or no about [call].
bool asksFor(PendingCall call, String screen, {required bool codex}) {
  if (!_yes[codex]!.hasMatch(screen)) return false;
  if (codex) return codexRequest(screen, '')?.request == call.request;
  final prompt = promptOn(screen);
  if (prompt == null) return false;
  final text = '${prompt.$1}\n${prompt.$2}', args = call.args;
  final file = args is Map ? '${args['file_path'] ?? ''}'.split('/').last : '';
  return isAbout(call, text) || file.isNotEmpty && text.contains(file);
}

/// The status of the agent, if it is in front in its pane, or why not.
Future<(List<Map>, String?)> _look(String block) async {
  final (status, process) = await (
    blockCall(block, 'program_status'),
    blockCall(block, 'process'),
  ).wait;
  final records = (status?['records'] as List? ?? []).whereType<Map>().toList();
  final agent = records
      .where((r) => r['app'] == 'claude-code' || r['app'] == 'codex')
      .firstOrNull;
  if (agent == null) return (records, _notRunning);
  final owner = agent['owner'], front = process?['foreground'];
  if (owner is! Map ||
      front is! Map ||
      owner['pid'] == null ||
      owner['pid'] != front['pid']) {
    return (records, _behind);
  }
  return (records, null);
}

Future<String?> _send(String block, String text, {bool submit = false}) async {
  try {
    // Through the input, so that no list of programs shows the message.
    final process = await Process.start(
        'rex', ['send', if (submit) '--submit', '-b', block]);
    process.stdin.add(utf8.encode(text));
    await process.stdin.close();
    final (_, _, code) = await (
      process.stdout.drain<void>(),
      process.stderr.drain<void>(),
      process.exitCode,
    ).wait;
    return code == 0 ? null : _failed;
  } on Exception {
    return _failed;
  }
}

/// Sends a message, as if the user wrote it in the pane.
Future<String?> sendMessage(String block, String text) async {
  final screen = await styledScreenOf(block);
  final (records, problem) = await _look(block);
  if (problem != null) return problem;
  if (records.any((r) => r['state'] == 'blocked')) return _asks;
  switch (inputOn(screen)) {
    case Input.draft:
      return _draft;
    case Input.none:
      return _noInput;
    case Input.empty:
      return _send(block, text.trim(), submit: true);
  }
}

/// Approves a request once, or rejects it. [at] is when the agent asked.
Future<String?> answerRequest(String block, PendingCall call, String at,
    {required bool approve, required bool codex}) async {
  final screen = await screenOf(block);
  final (records, problem) = await _look(block);
  if (problem != null) return problem;
  final waiting = records.where((r) => r['state'] == 'blocked').toList();
  if (waiting.length != 1 || '${waiting.first['updated_at']}' != at) {
    return _changed;
  }
  if (!asksFor(call, screen, codex: codex)) return _changed;
  return _send(
      block,
      !approve
          ? '\x1B'
          : codex
              ? 'y'
              : '1');
}
