/// Follows the session of an agent in a Rex pane.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'claude.dart';
import 'codex.dart';
import 'config.dart';
import 'explain.dart';
import 'item.dart';
import 'render.dart' show approved, denied;
import 'services.dart';

/// Messages kept, and tool calls and outputs kept, counted apart so that many
/// tool calls do not push the messages out.
const keepMessages = 300, keepTools = 1000;

/// Read of the end of a long transcript at first. It doubles until there are
/// enough messages.
const _firstRead = 8 << 20;

const waitingNote = '● Claude is waiting for you. Answer in its pane.';
const explainingNote = '● Claude is waiting for you. Explaining the request…';

class Reader {
  Reader(this.block, this.config, {required this.onlyTools});

  final String block;
  final Config config;

  /// Whether this is the sidebar that has no messages.
  final bool onlyTools;

  /// Whether tool calls show between the messages.
  bool withTools = false;

  /// What the bottom row says while the agent waits.
  String note = '';

  /// The one request that waits for an answer, and when the agent asked. Null
  /// if there is none, or more than one.
  (PendingCall, String)? waitsFor;
  bool get isCodex => _codex != null;

  /// Status checks that failed in a row.
  int failures = 0;

  final _messages = <(int, Item)>[], _tools = <(int, Item)>[];
  var _agent = Claude();

  /// What waits until Claude reads it: messages, and notices that do not show.
  final _queue = <Item>[];

  /// Reads the records when the agent is Codex.
  Codex? _codex;

  /// Of a request of Codex: how many answers the screen had before it.
  final _before = <Object?, int>{};
  File? _file;
  int _offset = 0, _number = 0, _count = 0;
  List<int> _tail = const [];
  Object? _asked;

  /// The last request, and its call.
  (String, PendingCall)? _seen;

  /// The text of the requests that came before their call.
  final _texts = <Object?, String>{};

  /// Requests without an answer yet, by the ID of their call, and since when
  /// the agent no longer waits for them.
  final _requests = <Object?, Item>{};
  final _left = <Object?, DateTime>{};
  Explanation? _explanation;

  /// The output of each call, by the input that they share.
  var _outputs = Map<Object?, Item>.identity();

  /// Whether a call failed. Null while it runs.
  bool? failed(Item call) => _outputs[call.args]?.failed;

  /// The items to show, in the order of the transcript. Between messages, a
  /// call stands for its output too.
  List<Item> get shown {
    final rows = onlyTools
        ? _tools
        : withTools
            ? ([..._messages, ..._tools]..sort((a, b) => a.$1.compareTo(b.$1)))
            : _messages;
    _outputs = Map.identity();
    for (final (_, item) in _tools) {
      if (item.kind == Kind.result) _outputs[item.args] = item;
    }
    return [
      for (final (_, item) in rows)
        if (onlyTools || item.kind != Kind.result) item,
      if (!onlyTools)
        for (final item in _queue)
          if (item.kind == Kind.queued) item
    ];
  }

  /// Follows the queue of Claude Code. True if it changed.
  bool _onQueue(Json record) {
    final text = record['content'];
    switch (record['operation']) {
      case 'enqueue':
        final typed =
            text is String && text.trim().isNotEmpty && !_notice.hasMatch(text);
        _queue.add(Item(typed ? Kind.queued : Kind.note, '${text ?? ''}'));
      case 'dequeue' when _queue.isNotEmpty:
        _queue.removeAt(0);
      case 'remove':
        final at = _queue.indexWhere((item) => item.text == '${text ?? ''}');
        if (at >= 0) _queue.removeAt(at);
      case 'popAll': // back in the input, to edit
        _queue.clear();
    }
    return true;
  }

  static final _notice = RegExp(r'^\s*<[a-z-]+[ >]');

  void _add(List<(int, Item)> to, Item item, int keep) {
    to.add((_number++, item));
    if (to.length > keep) to.removeAt(0);
  }

  /// Switches to the current transcript of the pane. True if it changed.
  Future<bool> followSession() async {
    final status = await blockRecords(block, 'program_status');
    final codex =
        status?.whereType<Map>().where((r) => r['app'] == 'codex').firstOrNull;
    final File? file;
    if (codex != null) {
      final owner = codex['owner'], pid = owner is Map ? owner['pid'] : null;
      file = pid is int ? await Codex.transcript(pid) : null;
    } else {
      final records = await blockRecords(block, 'program_resume_records');
      file = Claude.transcript(records ?? const []);
    }
    if (file == null || file.path == _file?.path) return false;
    open(file);
    return true;
  }

  void open(File file) {
    _file = file;
    dropExplanation();
    _requests.clear();
    _before.clear();
    _texts.clear();
    _seen = null;
    _left.clear();
    final codex = Codex.wrote(file);
    agentName = codex ? 'Codex' : 'Claude';
    final size = file.lengthSync();
    for (var length = _firstRead;; length *= 2) {
      _messages.clear();
      _tools.clear();
      _queue.clear();
      _agent = Claude();
      _codex = codex ? Codex() : null;
      _count = 0;
      _tail = const [];
      _offset = max(0, size - length);
      readNew(partial: _offset > 0);
      if (_offset <= length || _messages.length >= keepMessages) break;
    }
  }

  /// Reads what the agent added. True if the view has something new.
  /// [partial] drops the first line, which may start in its middle.
  bool readNew({bool partial = false}) {
    final file = _file;
    if (file == null) return false;
    final Uint8List added;
    try {
      final input = file.openSync();
      try {
        final size = input.lengthSync();
        if (size <= _offset) return false;
        input.setPositionSync(_offset);
        added = input.readSync(size - _offset);
      } finally {
        input.closeSync();
      }
    } on FileSystemException {
      return false;
    }
    _offset += added.length;
    final data =
        _tail.isEmpty ? added : Uint8List.fromList([..._tail, ...added]);
    var messages = false, tools = false, start = 0;
    if (partial) start = data.indexOf(10) + 1;
    for (var end = data.indexOf(10, start);
        end >= 0;
        start = end + 1, end = data.indexOf(10, start)) {
      try {
        final line = jsonDecode(utf8.decode(
            Uint8List.sublistView(data, start, end),
            allowMalformed: true));
        if (line is! Json) continue;
        if (line['type'] == 'queue-operation') messages |= _onQueue(line);
        for (final record in _codex?.convert(line) ?? [line]) {
          if (record['type'] == 'denied') {
            messages |= _refuse(record['timestamp']);
          }
          for (final item in _agent.messages(record)) {
            if (item.kind == Kind.agent) _count++;
            if (item.kind == Kind.you) {
              _queue.removeWhere((q) =>
                  q.kind == Kind.queued && q.text.trim() == item.text.trim());
            }
            final striped = item.kind == Kind.agent && _count.isEven;
            _add(_messages, item.copy(striped: striped), keepMessages);
            messages = true;
          }
          for (final item in _agent.tools(record)) {
            _add(_tools, item, keepTools);
            tools = true;
            if (item.kind == Kind.call) {
              _link(PendingCall(item.id, item.name, item.args));
            }
            if (item.kind == Kind.result) messages |= _settle(item);
          }
        }
      } on FormatException {
        continue;
      } on TypeError {
        continue; // a record in a form that this version does not know
      }
    }
    _tail = Uint8List.fromList(Uint8List.sublistView(data, start));
    return onlyTools ? tools : messages || tools && withTools;
  }

  /// Gives a request that came before its call the ID of the call.
  void _link(PendingCall call) {
    for (final id in _requests.keys.toList()) {
      final text = _texts[id];
      if (text == null || !isAbout(call, text)) continue;
      _texts.remove(id);
      _requests[call.id] = _requests.remove(id)!;
      if (_before.remove(id) case final at?) _before[call.id] = at;
      final since = _left.remove(id);
      if (since != null) _left[call.id] = since;
      if (_asked == id) {
        _asked = call.id;
        final seen = _seen;
        if (seen != null) _seen = (seen.$1, call);
      }
      return;
    }
  }

  /// Notes that the user stopped Codex, which denies what it still asks for.
  bool _refuse(Object? when) {
    final open = _requests.values.where((r) => r.answer.isEmpty).toList();
    for (final request in open) {
      request
        ..answer = denied
        ..when = when as String?;
    }
    return open.isNotEmpty;
  }

  /// Notes the answers that the screen of Codex shows. True if there is one.
  bool _readAnswers(String screen) {
    final answers = codexAnswers(screen);
    var changed = false;
    for (final MapEntry(key: id, value: request) in _requests.entries) {
      final at = _before[id];
      if (request.answer.isNotEmpty || at == null || at >= answers.length) {
        continue;
      }
      request
        ..answer = answers[at] ? approved : denied
        ..when = DateTime.now().toUtc().toIso8601String();
      changed = true;
    }
    return changed;
  }

  /// Notes what the user answered, now that the output of a call is there.
  /// Only a denial is in the transcript of an earlier session.
  bool _settle(Item result) {
    final said = Claude.denied(result);
    var request = _requests.remove(result.id);
    _left.remove(result.id);
    if (request == null) {
      if (said == null || skipped.contains(result.name)) return false;
      request = Item(Kind.approval,
          PendingCall(result.id, result.name, result.args).title);
      _add(_messages, request, keepMessages);
    }
    if (said == null && request.answer.isNotEmpty) return false;
    request
      ..answer = said == null ? approved : '$denied $said'
      ..when = result.when;
    return true;
  }

  /// Notes an approval while the call still runs. True if there is one. It
  /// waits a second, because a denial also ends the wait.
  bool settleRunning() {
    final now = DateTime.now();
    var changed = false;
    _left.removeWhere((id, since) {
      if (now.difference(since) < const Duration(seconds: 1)) return false;
      _requests[id]
        ?..answer = approved
        ..when = since.toUtc().toIso8601String();
      return changed = true;
    });
    return changed;
  }

  void _leave(Object? id) {
    if (_codex != null) return; // its screen or its transcript says it
    if (_requests[id]?.answer.isEmpty ?? false) {
      _left.putIfAbsent(id, DateTime.now);
    }
  }

  void dropExplanation() {
    _explanation?.stop();
    _explanation = null;
    _asked = null;
  }

  /// The call that the first request is about. The same request gives the same
  /// call for as long as it waits.
  Future<PendingCall?> _requested(List<Map> asks) async {
    if (_codex case final codex?) {
      final at = '${asks.first['updated_at']}', seen = _seen;
      if (seen != null && seen.$1 == at) return seen.$2;
      final screen = await screenOf(block);
      var call = codexRequest(screen, codex.running, id: '$at ');
      if (call == null) return null; // the prompt can still come
      if (seen != null && call.request == seen.$2.request) call = seen.$2;
      _before.putIfAbsent(call.id, () => codexAnswers(screen).length);
      _seen = (at, call);
      return call;
    }
    final calls = [
      for (final MapEntry(key: id, value: (name, args))
          in _agent.pending.entries)
        PendingCall(id, name, args)
    ];
    for (final ask in asks) {
      final request = '${ask['msg'] ?? ''}', at = '${ask['updated_at'] ?? ''}';
      final seen = _seen;
      if (seen != null && seen.$1 == '$at $request') return seen.$2;
      var call = choose(calls, request);
      call ??=
          choose(calls, request, screen: await screenOf(block), id: '$at ');
      if (call == null) continue; // the prompt can still come
      if (seen != null &&
          call.request.isNotEmpty &&
          call.request == seen.$2.request) {
        call = seen.$2;
      }
      _seen = ('$at $request', call);
      return call;
    }
    return null;
  }

  /// Notices when the agent waits for the user, and starts to explain what it
  /// asks for. Calls [ready] when the explanation is in the messages.
  Future<void> checkStatus(void Function() ready,
      {required String language}) async {
    final records = await blockRecords(block, 'program_status');
    failures = records == null ? failures + 1 : 0;
    if (records == null) return;
    if (_codex != null && _requests.values.any((r) => r.answer.isEmpty)) {
      if (_readAnswers(await screenOf(block))) ready();
    }
    final waiting =
        records.whereType<Map>().where((r) => r['state'] == 'blocked').toList();
    if (waiting.isEmpty) {
      waitsFor = null;
      _seen = null;
      _requests.keys.forEach(_leave);
      dropExplanation();
      note = '';
      return;
    }
    if (_explanation == null) note = waitingNote;
    final asks = waiting.where((r) => r['kind'] != 'question').toList();
    if (asks.isEmpty || onlyTools) {
      waitsFor = null;
      return;
    }
    // Rex says what each request is for, such as "approve Bash: npm test".
    final call = await _requested(asks);
    waitsFor = call == null || waiting.length > 1
        ? null
        : (call, '${waiting.first['updated_at']}');
    if (call == null || call.id == _asked) return;
    _leave(_asked);
    dropExplanation();
    _asked = call.id;
    _left.remove(call.id);
    final args = call.args;
    final command = args is Map ? args['command'] ?? args['prompt'] : null;
    if (call.request.isNotEmpty) _texts[call.id] = call.request;
    final request = _requests[call.id] ??= Item(
        Kind.approval,
        config.explain || command == null
            ? call.title
            : '${call.title}\n```${args is Map && args['command'] != null ? 'bash' : ''}\n$command\n```');
    if (!_messages.any((row) => row.$2 == request)) {
      _add(_messages, request, keepMessages);
    }
    ready();
    if (!config.explain) return;
    note = explainingNote;
    final explanation =
        _explanation = Explanation(call, config, language: language);
    unawaited(explanation.text.then((text) {
      if (_explanation != explanation) return; // answered in the meantime
      _explanation = null;
      note = waitingNote;
      request.text = '${call.title}\n$text';
      ready();
    }));
  }

  /// What a pop-up shows for [item]: a call goes together with its output.
  (List<Item>, List<String>) expanded(Item item) {
    if (!item.isTool) {
      return (
        [
          if (item.text.trim().isNotEmpty)
            item.copy(
                kind: item.kind == Kind.you || item.kind == Kind.queued
                    ? Kind.agent
                    : null,
                images: const [],
                striped: false)
        ],
        item.images
      );
    }
    final parts = [
      for (final (_, i) in _tools)
        if (identical(i.args, item.args)) i
    ];
    if (!parts.contains(item)) parts.add(item);
    return (
      [for (final p in parts) p.copy(images: const [])],
      [for (final p in parts) ...p.images]
    );
  }
}
