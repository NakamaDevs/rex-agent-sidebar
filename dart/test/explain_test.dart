import 'package:agent_sidebar/explain.dart';
import 'package:test/test.dart';

void main() {
  final test1 = PendingCall(
      '1', 'Bash', {'command': 'npm test', 'description': 'Run tests'});
  final push = PendingCall('2', 'Bash', {'command': 'git push'});

  test('takes the call that the request names', () {
    expect(choose([test1, push], 'approve Bash: npm test')?.id, '1');
    expect(choose([test1, push], 'approve Bash: git push')?.id, '2');
  });

  test('never explains another call that is still running', () {
    final call = choose([test1], 'approve Bash: rm -rf build')!;
    expect(call.id, startsWith(requestId));
    expect((call.args as Map)['command'], 'rm -rf build');
    expect(
        isAbout(PendingCall('3', 'Bash', {'command': 'rm -rf build'}),
            call.request),
        isTrue);
  });

  test('gives the tool of a connector a readable title', () {
    String title(String name) => PendingCall('1', name, {'a': 'b'}).title;
    expect(title('mcp__claude_ai_Slack__slack_send_message'),
        'Slack: send message');
    expect(title('mcp__mail__send'), 'mail: send');
    expect(title('Edit'), 'Edit');
  });

  test('puts the headings in Spanish', () {
    expect(
        spanishHeadings(
            '**In short:** Sí.\n\n**Steps**\n1. Uno\n\n**Careful:** No.'),
        '**En resumen:** Sí.\n\n**Pasos**\n1. Uno\n\n**Cuidado:** No.');
  });

  test('leaves questions alone', () {
    expect(choose([], 'approve AskUserQuestion'), isNull);
    expect(choose([], ''), isNull);
  });

  group('a tool whose request does not say what it does', () {
    final screen = [
      '⏺ Bash(npm test)',
      '  ⎿  Waiting…',
      '',
      '─' * 40,
      ' Tool use',
      ' Mail — Send message Tool: (MCP)',
      '╌' * 40,
      ' to: "ana@example.com"',
      ' message:',
      '   │ The new version is live. All the steps',
      '   │ passed.',
      '╌' * 40,
      ' │ This tool: Mail — Send message',
      ' Do you want to proceed?',
      ' ❯ 1. Yes',
      '   2. No',
    ].join('\n');
    final send = PendingCall('5', 'mcp__mail__send', {
      'to': 'ana@example.com',
      'message': 'The new version is live. All the steps passed.',
    });

    test('is read from its prompt', () {
      expect(choose([test1], 'approve Mailed'), isNull);
      final call = choose([test1], 'approve Mailed', screen: screen)!;
      expect(call.title, 'Mail — Send message');
      expect('${call.args}', contains('The new version is live.'));
      expect('${call.args}', isNot(contains('npm test')));
      expect(isAbout(send, call.request), isTrue);
      expect(isAbout(test1, call.request), isFalse);
    });

    test('is found in the transcript with its prompt', () {
      expect(choose([send, test1], 'approve Mailed', screen: screen)?.id, '5');
    });

    test('can have spaces in its name', () {
      final call = choose([test1], 'approve mail - send (MCP)', screen: screen);
      expect(call?.title, 'Mail — Send message');
    });

    test('is left alone when the screen has no prompt', () {
      expect(choose([test1], 'approve Mailed', screen: '⏺ Done\n❯ '), isNull);
    });
  });
}
