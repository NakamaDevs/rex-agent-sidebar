import 'package:agent_sidebar/claude.dart';
import 'package:agent_sidebar/codex.dart';
import 'package:agent_sidebar/explain.dart';
import 'package:agent_sidebar/item.dart';
import 'package:test/test.dart';

Json event(Json item) => {
      'type': 'event_msg',
      'timestamp': '2026-12-30T15:00:02Z',
      'payload': {
        'type': 'item_completed',
        'item': item,
        'started_at_ms': 1798642800000
      }
    };

List<Item> read(Json record, {bool tools = false}) {
  final claude = Claude();
  return [
    for (final r in Codex().convert(record))
      ...tools ? claude.tools(r) : claude.messages(r)
  ];
}

String prompt(List<String> box) => [
      '• Working',
      '',
      ...box,
      '',
      '› 1. Yes, proceed (y)',
      '  2. No, and tell Codex what to do differently (esc)',
      '',
      '  Press enter to confirm or esc to cancel',
    ].join('\n');

void main() {
  test('reads the messages of both sides', () {
    final you = read(event({
      'type': 'UserMessage',
      'id': '1',
      'content': [
        {'type': 'text', 'text': 'Hello'}
      ]
    })).single;
    expect((you.kind, you.text), (Kind.you, 'Hello'));
    final agent = read(event({
      'type': 'AgentMessage',
      'id': '2',
      'content': [
        {'type': 'Text', 'text': 'Hi'}
      ]
    })).single;
    expect((agent.kind, agent.text), (Kind.agent, 'Hi'));
  });

  test('reads a command with its output', () {
    final [call, result] = read(
        event({
          'type': 'CommandExecution',
          'id': '3',
          'status': 'completed',
          'command': ['/bin/zsh', '-lc', 'ls nothing'],
          'aggregated_output': 'No such file',
          'exit_code': 1,
        }),
        tools: true);
    expect((call.args as Map)['command'], 'ls nothing');
    expect((result.text, result.failed), ('No such file', true));
  });

  test('reads the two sides of a change', () {
    final [call, _] = read(
        event({
          'type': 'FileChange',
          'id': '4',
          'status': 'completed',
          'stdout': 'ok',
          'changes': {
            '/a/notes.txt': {
              'type': 'update',
              'unified_diff': '@@ -1,2 +1,2 @@\n one\n-two\n+three\n'
            }
          }
        }),
        tools: true);
    expect(call.name, 'Edit');
    expect(call.args, {
      'file_path': '/a/notes.txt',
      'old_string': 'two',
      'new_string': 'three'
    });
  });

  test('a declined command counts as denied', () {
    final result = read(
            event({
              'type': 'CommandExecution',
              'id': '5',
              'status': 'declined',
              'command': ['ls'],
              'aggregated_output': '',
            }),
            tools: true)
        .last;
    expect(Claude.denied(result), isNotNull);
  });

  test('finds the command that a prompt is about', () {
    final call = codexRequest(
        prompt([
          '  Would you like to run the following command?',
          '',
          '  Reason: Allow the',
          '  file?',
          '',
          r'  $ touch a.txt &&',
          '    ls',
        ]),
        '')!;
    expect(call.args,
        {'command': 'touch a.txt &&\nls', 'reason': 'Allow the file?'});
    expect(
        isAbout(PendingCall('6', 'Bash', {'command': 'touch a.txt && ls'}),
            call.request),
        isTrue);
  });

  test('finds the file and the code that a prompt is about', () {
    final call = codexRequest(
        prompt([
          '  Would you like to make the following edits?',
          '',
          '  Destination: /a/notes.txt',
        ]),
        'the patch')!;
    expect(call.title, 'Edit `notes.txt`');
    expect('${call.args}', contains('the patch'));
  });

  test('finds no request without a prompt', () {
    expect(codexRequest('• Done\n\n› Ask Codex to do anything', ''), isNull);
  });

  test('reads the answers in order', () {
    expect(
        codexAnswers('✔ You approved codex to run a\n• Ran a\n'
            '✗ You canceled the request to run b'),
        [true, false]);
  });
}
