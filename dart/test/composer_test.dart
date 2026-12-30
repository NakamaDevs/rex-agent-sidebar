import 'dart:convert';

import 'package:agent_sidebar/composer.dart';
import 'package:agent_sidebar/explain.dart';
import 'package:agent_sidebar/pager.dart';
import 'package:agent_sidebar/pane.dart';
import 'package:test/test.dart';

String bytes(String s) => latin1.decode(utf8.encode(s));
String plain(String s) => s.replaceAll(RegExp('\x1B\\[[0-9;]*[A-Za-z]'), '');

void main() {
  late Pager pager;
  late List<Event> events;
  setUp(() {
    pager = Pager(copy: (_) async => true)..composer = Composer();
    events = [];
    pager.events.listen(events.add);
  });
  String typed(List<String> keys) {
    for (final k in keys) {
      pager.feed(bytes(k));
    }
    return pager.composer!.text;
  }

  test('keys scroll until the user starts to write', () {
    expect(typed(['j', 'G', 'x']), '');
    expect(typed(['i', 'jq q G']), 'jq q G');
  });
  test('edits text with accents and emoji', () {
    expect(typed(['i', 'año 👩‍💻', '\x7F']), 'año ');
    expect(typed(['\x1B[D', '\x1B[D', 'x', '\x17']), 'o ');
    expect(
        typed(['\x15', '\x1B[F', 'a', '\x1B\r', 'b', '\x01', '-']), 'o a\n-b');
  });
  test('takes a character that comes in two pieces', () {
    final n = bytes('ñ');
    pager
      ..feed('i')
      ..feed(n[0])
      ..feed(n[1]);
    expect(pager.composer!.text, 'ñ');
  });
  test('Enter sends and a pasted line break does not', () async {
    expect(typed(['\x1B[200~one\ntwo\x1B[201~']), 'one\ntwo');
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
    typed(['\r']);
    await Future<void>.delayed(Duration.zero);
    expect((events.single as Send).text, 'one\ntwo');
  });
  test('an empty text is not sent', () async {
    typed(['i', '  ', '\r']);
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
  });
  test('long text wraps, and the rows follow the cursor', () {
    typed(['i', '${'word ' * 60}end']);
    final rows = pager.composer!.rows(30).map(plain).toList();
    expect(rows, hasLength(6));
    expect(rows.last, contains('end'));
  });

  group('the input of the pane', () {
    const rule = '\x1B[38;2;136;136;136m──────\x1B[0m';
    test('of Claude', () {
      expect(inputOn('$rule\n❯\u00A0\x1B[0m\x1B[2mTry "x"\x1B[0m\n$rule\n'),
          Input.empty);
      expect(inputOn('$rule\n❯\u00A0\n$rule\n  mode'), Input.empty);
      expect(inputOn('$rule\n❯\u00A0my draft\n$rule\n'), Input.draft);
      expect(inputOn('$rule\n❯\u00A0\n  second line\n$rule\n'), Input.draft);
      expect(inputOn(' ❯ 1. Yes\n   2. No'), Input.none);
      expect(inputOn('% '), Input.none);
    });
    test('of Codex', () {
      const back = '\x1B[38;2;255;255;255m\x1B[48;2;65;69;76m';
      expect(
          inputOn(
              '› old message\n$back›\x1B[0m$back \x1B[0m\x1B[2m${back}Ask Codex\x1B[0m\n  model'),
          Input.empty);
      expect(
          inputOn('$back›\x1B[0m$back my draft \x1B[0m\n  model'), Input.draft);
    });
  });

  group('a request on the screen', () {
    final touch = PendingCall('1', 'Bash', {'command': 'touch first.txt'});
    String claude(String command, String first) =>
        '⎿ \$ touch first.txt\n${'─' * 40}\n Bash command\n\n $command\n\n Do you want to proceed?\n'
        ' ❯ $first\n   2. No\n\n esc to cancel';
    test('is the one that the user saw', () {
      expect(asksFor(touch, claude('touch first.txt', '1. Yes'), codex: false),
          isTrue);
      expect(
          asksFor(touch, claude('rm -r all', '1. Yes'), codex: false), isFalse);
      expect(
          asksFor(touch, claude('touch first.txt', '1. Yes, and allow all'),
              codex: false),
          isFalse);
      expect(asksFor(touch, 'touch first.txt', codex: false), isFalse);
    });
    test('of Codex', () {
      String screen(String c) =>
          '  Would you like to run the following command?\n\n  \$ $c\n\n› 1. Yes, proceed (y)\n  2. No (esc)';
      final call = codexRequest(screen('touch a'), '')!;
      expect(asksFor(call, screen('touch a'), codex: true), isTrue);
      expect(asksFor(call, screen('touch b'), codex: true), isFalse);
    });
  });
}
