/// End-to-end tests: the sidebar in real Rex panes, with simulated clicks.
///
///   dart run tool/e2e.dart          a scripted agent, so no model is used
///   dart run tool/e2e.dart live     real Claude Code and Codex, which uses
///                                   your accounts
///   dart run tool/e2e.dart all      both
///
/// Add "claude" or "codex" to test only that one. It tests the compiled
/// program, so run scripts/build.sh first, or add --source to run the source
/// code. The sessions close at the end, and your settings and conversations
/// are not used. --keep leaves the sessions open.
library;

import 'dart:convert';
import 'dart:io';

final root = File.fromUri(Platform.script).parent.parent.parent.path;
final env = {
  for (final MapEntry(:key, :value) in Platform.environment.entries)
    if (!key.startsWith(RegExp('REX_BLOCK|REX_SESSION|CLAUDE'))) key: value,
};
late final String realRex;
late final List<String> sidebar;

const view = '''
local o={} for _,w in ipairs(rex.session.view{}.windows) do
for _,l in ipairs(w.layers) do for _,b in ipairs(l.blocks or {}) do
o[#o+1]={id=b.block_id,label=b.label or ""} end end end return o''';
const split = '''
local _,err=rex.session.new_split{anchor_id=rex.args.anchor,direction="horizontal",
side="before",ratio=0.5,focus=false,layout=rex.layout.block{
flavor="com.superlogical.terminal.shell",label="e2e sidebar",
options={command=rex.args.command}}} if err~=nil then error(err,0) end''';

Future<String> rex(List<String> args) async {
  final r = await Process.run(realRex, args,
      environment: env, includeParentEnvironment: false, stdoutEncoding: utf8);
  return r.exitCode == 0 ? r.stdout as String : '';
}

Future<void> pause(int milliseconds) =>
    Future.delayed(Duration(milliseconds: milliseconds));

/// Waits until [check] is true, and returns whether it was.
Future<bool> until(Future<bool> Function() check, [int seconds = 8]) async {
  final watch = Stopwatch()..start();
  while (true) {
    if (await check()) return true;
    if (watch.elapsed.inSeconds >= seconds) return false;
    await pause(200);
  }
}

int count(String text, String word) => word.allMatches(text).length;

String whichProgram(String name) => (env['PATH'] ?? '')
    .split(':')
    .map((folder) => '$folder/$name')
    .firstWhere((path) => File(path).existsSync(), orElse: () => '');

/// A Rex session with panes to read and click.
class Session {
  Session._(this.id);
  final String id;
  late final String first;

  static Future<Session> start(
      String label, String cwd, List<String> command) async {
    final out = await rex([
      ...['new', label, '--keep-open', '--cwd', cwd, '--shell', 'none'],
      ...['--json', '--', ...command],
    ]);
    final s = Session._(RegExp('session:[0-9a-f-]+').firstMatch(out)![0]!);
    await until(() async => (await s.panes()).isNotEmpty);
    s.first = (await s.panes()).first.$1;
    return s;
  }

  /// The ID and the label of each pane.
  Future<List<(String, String)>> panes() async {
    try {
      return [
        for (final p
            in (jsonDecode(await rex(['do', '-s', id, '-e', view])) as List)
                .cast<Map<String, dynamic>>())
          (p['id'] as String, p['label'] as String)
      ];
    } on Exception {
      return [];
    }
  }

  Future<String?> pane(String label) async =>
      (await panes()).where((p) => p.$2.startsWith(label)).firstOrNull?.$1;

  Future<String> raw(String pane, [String form = 'text']) =>
      rex(['capture', '-s', id, '-b', pane, '--format=$form']);

  static final _marks =
      RegExp('[\u{10eeee}\u0300-\u036f\u0483-\u0487]', unicode: true);

  Future<String> screen(String pane) async =>
      (await raw(pane)).replaceAll(_marks, '');

  Future<void> send(String pane, String text) => rex([
        ...['block', 'call', '-s', id, '-b', pane, 'write'],
        jsonEncode({'data': text}),
      ]);

  /// How many columns a text takes. The marks of an icon take none.
  static int _cells(String s) =>
      s.replaceAll(RegExp('[\u0300-\u036f\u0483-\u0487]'), '').runes.length;

  Future<void> click(String pane, String word,
      {int times = 1, bool option = false}) async {
    final lines = (await raw(pane)).split('\n');
    final y = lines.lastIndexWhere((line) => line.contains(word));
    if (y < 0) throw StateError('not on screen: $word');
    final x = _cells(lines[y].split(word).first) + 2;
    final button = option ? 8 : 0;
    for (var i = 0; i < times; i++) {
      await send(pane, '\x1B[<$button;$x;${y + 1}M\x1B[<$button;$x;${y + 1}m');
    }
  }

  /// Selects from the start of one text to the end of another.
  Future<void> drag(String pane, String from, String to) async {
    final lines = (await raw(pane)).split('\n');
    final y1 = lines.lastIndexWhere((l) => l.contains(from));
    final y2 = lines.lastIndexWhere((l) => l.contains(to));
    if (y1 < 0 || y2 < 0) throw StateError('not on screen: $from, $to');
    final x1 = _cells(lines[y1].split(from).first) + 1;
    final x2 = _cells(lines[y2].split(to).first + to);
    await send(
        pane,
        '\x1B[<0;$x1;${y1 + 1}M\x1B[<32;${x1 + 1};${y1 + 1}M'
        '\x1B[<32;$x2;${y2 + 1}M\x1B[<0;$x2;${y2 + 1}m');
  }

  Future<void> kill() => rex(['kill', id]);
}

class Checks {
  Checks(this.name);
  final String name;
  final failed = <(String, String)>[];
  int total = 0;

  bool call(String what, bool ok, [Object seen = '']) {
    total++;
    if (!ok) failed.add((what, '$seen'));
    print('${ok ? 'ok  ' : 'FAIL'} ${name.padRight(12)} $what');
    return ok;
  }
}

/// A picture with one pixel.
const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9Q'
    'DwADhgGAWjR9awAAAABJRU5ErkJggg==';

// The scripted agent.

/// Writes what an agent would write: its transcript, status and screen.
abstract class Agent {
  Agent(this.folder);
  final String folder;
  String get app;
  String get name;

  /// The key that approves a request, and the line where the user writes.
  String get yes;
  String line(String text);
  late final File file;
  int process = pid, calls = 0;
  List<String> answers = [];

  Future<void> start() async {
    state('working');
    screen('');
  }

  void write(Map<String, Object?> record) =>
      file.writeAsStringSync('${jsonEncode({'timestamp': now(), ...record})}\n',
          mode: FileMode.append);

  String now() => DateTime.now().toUtc().toIso8601String();

  void put(String name, String text) =>
      (File('$folder/$name.new')..writeAsStringSync(text))
          .renameSync('$folder/$name');

  void screen(String text) => put('screen', text);

  void state(String state, [Map<String, Object?> more = const {}]) {
    put(
        'program_status',
        jsonEncode({
          'records': [
            {
              'app': app,
              'state': state,
              'updated_at': now(),
              'owner': {'pid': process},
              ...more,
            }
          ]
        }));
    front(process);
  }

  /// The program that gets the keys in the pane.
  void front(int pid) => put(
      'process',
      jsonEncode({
        'foreground': {'pid': pid}
      }));

  /// Shows the line where the user writes to the agent.
  void input([String draft = '']) => screen([
        ...answers,
        line(draft.isEmpty ? '\x1B[2mTry this\x1B[0m' : draft),
      ].join('\n'));

  void user(String text, {bool image = false});
  void queued(String text);
  void say(String text);
  void run(String command, String output);
  void ask(String command);
  void approve();
  void deny();
}

class ClaudeAgent extends Agent {
  ClaudeAgent(super.folder);
  @override
  final app = 'claude-code', name = 'Claude', yes = '1';
  static final _rule = '─' * 30;
  late String _key;

  @override
  String line(String text) => '$_rule\n❯\u00A0$text\n$_rule';

  @override
  Future<void> start() async {
    const session = '11111111-2222-3333-4444-555555555555';
    file = File('$folder/claude/projects/demo/$session.jsonl')
      ..createSync(recursive: true);
    await super.start();
    put(
        'program_resume_records',
        jsonEncode({
          'records': [
            {
              'program': 'claude',
              'program_path': '$folder/bin/claude',
              'command': ['claude', '--resume', session],
            }
          ]
        }));
  }

  @override
  void user(String text, {bool image = false}) => write({
        'type': 'user',
        'origin': {'kind': 'human'},
        'message': {
          'content': [
            {'type': 'text', 'text': text},
            if (image)
              {
                'type': 'image',
                'source': {
                  'type': 'base64',
                  'media_type': 'image/png',
                  'data': png,
                }
              },
          ]
        },
      });

  @override
  void queued(String text, [String kind = 'human']) => write({
        'type': 'attachment',
        'isSidechain': false,
        'attachment': {
          'type': 'queued_command',
          'prompt': text,
          'origin': {'kind': kind},
        },
      });

  void queue(String operation, [String? text]) => write({
        'type': 'queue-operation',
        'operation': operation,
        if (text != null) 'content': text,
      });

  @override
  void say(String text) => write({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': text}
          ]
        },
      });

  void _result(String key, String output, {bool failed = false}) => write({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': key,
              'content': output,
              'is_error': failed,
            }
          ]
        },
      });

  String _call(String command) {
    final key = 'call-${++calls}';
    write({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': key,
            'name': 'Bash',
            'input': {'command': command},
          }
        ]
      },
    });
    return key;
  }

  @override
  void run(String command, String output) => _result(_call(command), output);

  @override
  void ask(String command) {
    _key = _call(command);
    screen('$_rule\n Bash command\n\n   $command\n\n'
        ' Do you want to proceed?\n ❯ 1. Yes\n   2. No');
    state('blocked', {'msg': 'approve Bash: $command'});
  }

  @override
  void approve() => state('working'); // the output comes later

  @override
  void deny() {
    _result(_key, "The user doesn't want to proceed with this tool use.",
        failed: true);
    state('done');
  }
}

class CodexAgent extends Agent {
  CodexAgent(super.folder);
  @override
  final app = 'codex', name = 'Codex', yes = 'y';

  @override
  String line(String text) => '› $text\n\n  model';

  @override
  Future<void> start() async {
    file = File('$folder/rollout-2026-01-01T00-00-00-e2e.jsonl');
    write({
      'type': 'session_meta',
      'payload': {'id': 'e2e', 'source': 'cli'},
    });
    // Codex keeps it open, which is how the sidebar finds it. Each agent
    // needs its own process for that.
    process = (await Process.start(
            '/bin/sh', ['-c', r'exec /bin/sleep 300 < "$0"', file.path]))
        .pid;
    await super.start();
    put('program_resume_records', '{"records": []}');
  }

  void _item(Map<String, Object?> item) => write({
        'type': 'event_msg',
        'payload': {
          'type': 'item_completed',
          'item': {'id': 'item-${++calls}', ...item},
        },
      });

  @override
  void user(String text, {bool image = false}) => _item({
        'type': 'UserMessage',
        'content': [
          {'type': 'text', 'text': text},
          if (image)
            {'type': 'image', 'image_url': 'data:image/png;base64,$png'},
        ],
      });

  @override
  void queued(String text) => user(text);

  @override
  void say(String text) => _item({
        'type': 'AgentMessage',
        'content': [
          {'type': 'Text', 'text': text}
        ],
      });

  @override
  void run(String command, String output) => _item({
        'type': 'CommandExecution',
        'status': 'completed',
        'exit_code': 0,
        'command': ['/bin/zsh', '-lc', command],
        'aggregated_output': output,
      });

  @override
  void ask(String command) {
    screen([
      ...answers,
      '\n  Would you like to run the following command?\n\n  \$ $command\n',
      '› 1. Yes, proceed (y)',
      '  2. No, and tell Codex what to do differently (esc)',
    ].join('\n'));
    state('blocked');
  }

  void _answered(String answer, String next) {
    answers.add(answer);
    screen(answers.join('\n'));
    state(next);
  }

  @override
  void approve() => _answered('✔ You approved codex to run it', 'working');

  @override
  void deny() => _answered('✗ You canceled the request to run it', 'done');
}

/// Programs that take the place of the real ones, by name.
Map<String, String> fakes(String folder) => {
      // Answers for the scripted agent. The rest goes to the real rex.
      'rex': '''
case "\$1 \$2" in
  "block call") [ ! -e "$folder/gone" ] || exit 1; exec cat "$folder/\$5" ;;
  "capture -b") exec cat "$folder/screen" ;;
  "send "*) { echo "\$*"; cat; } > "$folder/sent.new"; exec mv "$folder/sent.new" "$folder/sent" ;;
esac
exec "$realRex" "\$@"
''',
      'claude': r'''
case "$*" in
  *"Translate each message"*) exec sed 's/<message id="[0-9]*">/&ES /' ;;
esac
cat > /dev/null
printf '**In short:** Explained by the test.\n\n**Steps**\n1. One step.\n\n**Careful:** Nothing.\n'
''',
      // Notes what it translates, one request in each line.
      'translate': '''
sleep 1.5
while IFS= read -r line; do
  printf '%s\\n' "\$line" >> "$folder/translated"
  printf '%s\\n' "\$line" | sed "s/\\"text\\": *\\"/&\$(echo "\$1" | tr a-z A-Z) /"
done
''',
      'editor': '''
for f; do echo "\$f"; cat "\$f"; done > "$folder/edited"
sleep 1
''',
      'pbcopy': 'exec cat > "$folder/clipboard"\n',
    };

Map<String, Object?> config(String folder, [String model = 'test']) => {
      'explain': true,
      'language': 'es',
      'translator': 'claude',
      'model': model,
      'icons': '$root/icons',
      'data': '$folder/data',
      'key': 'KEY',
      'help': {
        'en': 'The settings of the test',
        'es': 'Los ajustes de la prueba',
      },
    };

String temporary(String name) =>
    Directory.systemTemp.createTempSync(name).resolveSymbolicLinksSync();

Future<Checks> replay(String name, {required bool keep}) async {
  final check = Checks(name);
  final folder = temporary('agent-sidebar-e2e-');
  Directory('$folder/bin').createSync();
  for (final MapEntry(:key, :value) in fakes(folder).entries) {
    File('$folder/bin/$key').writeAsStringSync('#!/bin/sh\n$value');
    Process.runSync('chmod', ['+x', '$folder/bin/$key']);
  }
  final agent = name == 'claude' ? ClaudeAgent(folder) : CodexAgent(folder);
  await agent.start();
  agent
    ..user('Please find the green lamp')
    ..say('I look in the kitchen first.')
    ..run('echo noise-command', 'noise-output');
  final start = [
    ...['/usr/bin/env', 'PATH=$folder/bin:${env['PATH']}'],
    ...['CLAUDE_CONFIG_DIR=$folder/claude', ...sidebar],
  ];
  Future<Session> open(
          String title, List<String> what, Map<String, Object?> options) =>
      Session.start('e2e $title', folder,
          [...start, ...what, '--config', jsonEncode(options)]);

  final s = await open(name, ['sidebar', 'test', 'messages'], config(folder));
  final pane = s.first;
  Future<String> see() => s.screen(pane);
  Future<bool> shows(String word, [String also = '', String third = '']) =>
      until(() async {
        final seen = await see();
        return [word, also, third].every(seen.contains);
      });
  Future<bool> hides(String word, [int seconds = 8]) =>
      until(() async => !(await see()).contains(word), seconds);
  Future<String?> popup() => s.pane('agent popup');
  Future<bool> popUpShows(String word) async {
    final ok = await until(() async {
      final p = await popup();
      return p != null && (await s.screen(p)).contains(word);
    }, 6);
    if (await popup() case final p?) await s.send(p, '\x1B');
    return ok && await until(() async => await popup() == null, 5);
  }

  var seen = '';

  /// Whether a file of the test gets this text. It is deleted after that.
  Future<bool> got(String file, String expected) async {
    final f = File('$folder/$file');
    String now() => f.existsSync() ? f.readAsStringSync() : 'nothing';
    final ok = await until(() async => now() == expected, 5);
    seen = now();
    if (f.existsSync()) f.deleteSync();
    return ok;
  }

  Future<bool> copied(String text) => got('clipboard', text);
  Future<bool> sent(String options, String text) =>
      got('sent', '$options\n$text');
  bool nothingSent() => !File('$folder/sent').existsSync();

  /// The style of a word, as the HTML of Rex gives it.
  Future<String> style(String word) async {
    final parts = (await s.raw(pane, 'html')).split(word);
    return RegExp('<[^>]*>').allMatches(parts[parts.length - 2]).last[0]!;
  }

  try {
    check('shows the messages of both',
        await shows('green lamp', 'kitchen first'), await see());
    check('hides the tools', !(await see()).contains('noise'));
    check('shows the shortcut', (await see()).contains('KEY show/hide'));

    agent.say(
        'Found it on the table. Press <kbd>q</kbd><kbd>q</kbd>, not `<kbd>`.');
    check('adds a new message', await shows('on the table'), await see());
    check('shows keys without their HTML', await shows('Press q q, not <kbd>.'),
        await see());
    agent.queued('Also clean the red cup');
    check('adds a message sent while it works', await shows('the red cup'),
        await see());
    if (agent is ClaudeAgent) await _queue(agent, check, see, shows);

    final off = await style('Tools');
    await s.click(pane, 'Tools');
    check(
        'button shows the tools',
        await shows('Bash  echo noise-command') &&
            !(await see()).contains('noise-output'),
        await see());
    check('the button has another color while it is on',
        await style('Tools') != off, off);
    await s.click(pane, 'Tools');
    check('button hides the tools', await hides('noise'), await see());

    await s.click(pane, 'on the table');
    await pause(1200);
    check('one click opens nothing', await popup() == null);
    await s.click(pane, 'on the table', times: 2);
    check('double click opens the message', await popUpShows('on the table'));
    await s.click(pane, 'on the table', option: true);
    check('option click opens the message', await popUpShows('on the table'));
    await s.click(pane, 'show/hide');
    check('the shortcut opens the help',
        await popUpShows('settings of the test'));

    await s.drag(pane, 'on the', 'table');
    check('selected text is copied', await copied('on the table'), seen);
    check('says how much was copied', await shows('✓ 12 characters copied'),
        await see());
    check('a selection opens nothing', await popup() == null);
    check('the note goes away', await hides('copied', 6), await see());
    final long = List.generate(40, (i) => 'word$i').join(' ');
    agent.user('Start\nof it $long end-of-mine');
    final hint = 'Message ${agent.name}…';
    check(
        'shows a long message in full',
        await shows('end-of-mine', 'word20') &&
            !(await see()).replaceAll(hint, '').contains('…'),
        await see());
    await s.drag(pane, 'of it', 'end-of-mine');
    check('wrapped rows are copied as one line',
        await copied('of it $long end-of-mine'), seen);
    await s.drag(pane, 'Start', 'of it');
    check('keeps the line breaks of a message', await copied('Start\nof it'),
        seen);

    agent.user('Look at this picture', image: true);
    check('names an image', await shows('1 image'), await see());
    await s.click(pane, '1 image', times: 2);
    check(
        'double click opens the image',
        await until(() async {
          final p = await popup();
          final text = p == null ? '' : await s.screen(p);
          return text.contains('Esc to close') &&
              !text.contains('could not be shown');
        }, 6));
    if (await popup() case final p?) await s.send(p, '\x1B');
    await until(() async => await popup() == null, 5);

    agent.say('Shall I paint every one of the wooden chairs in the garden '
        'blue, or do you want to keep the natural color of all of them '
        'for the rest of the summer?');
    await shows('of the summer?');
    final colors = [
      for (final w in ['Shall I', 'the summer', 'Look at']) await style(w)
    ];
    check('a question has one color on all its lines',
        colors[0] == colors[1] && colors[1] != colors[2], colors);

    agent.ask('make first-test');
    check(
        'explains a request',
        await shows('${agent.name} asks to', 'first-test') &&
            await shows('Explained by the test', 'Careful:'),
        await see());
    check('says that the agent waits',
        await shows('${agent.name} is waiting for you'), await see());
    agent.approve();
    check('shows that it was approved', await shows('✓ Approved'), await see());
    agent.ask('make second-test');
    await shows('second-test', 'is waiting for you');
    await until(() async => count(await see(), 'Explained by the test') > 1);
    agent.deny();
    check('shows that it was denied', await shows('✗ Denied'), await see());
    check('keeps the first answer', (await see()).contains('✓ Approved'));
    check('stops saying that it waits', await hides('is waiting'), await see());

    await s.drag(pane, 'Explained by', 'Careful: Nothing.');
    check(
        'a request is copied without its bar',
        await copied('Explained by the test.\n\n'
            'Steps\n1. One step.\n\nCareful: Nothing.'),
        seen);

    await s.click(pane, 'Translate');
    check(
        'lists the languages',
        await shows('✓ Original', 'English') &&
            await shows('Español', 'Français'),
        await see());
    await s.click(pane, 'KEY show');
    check('a click elsewhere closes the list',
        await hides('Français') && await popup() == null, await see());
    await s.click(pane, 'Translate');
    await shows('Español');
    await s.click(pane, 'Español');
    check(
        'translates',
        await shows('ES Bash: make second-test', 'En resumen:', 'Cuidado:') &&
            await shows('✗ Rechazado', ' Español '),
        await see());
    check('the list is closed', !(await see()).contains('Français'));
    agent.ask('make third-test');
    check(
        'explains in Spanish',
        await shows('${agent.name} pide permiso para', 'third-test') &&
            await shows('En resumen:', 'Pasos', 'Cuidado:'),
        await see());
    agent.approve();
    await shows('✓ Aprobado');
    await s.click(pane, 'Español');
    check('marks the language', await shows('✓ Español'), await see());
    await s.click(pane, 'Original');
    check('goes back to the original',
        await hides('ES Bash') && await shows('✗ Denied'), await see());

    // Writing to the agent, and answering it.
    agent
      ..input()
      ..state('idle');
    check('has a line to write in', await shows(hint), await see());
    await s.click(pane, 'Message ${agent.name}');
    await shows('Enter sends');
    await s.send(pane, 'qqq ñandú\x1B\rtwo');
    check(
        'shows what is written', await shows('qqq ñandú', 'two'), await see());
    await s.send(pane, '\r');
    check('sends the message',
        await sent('send --submit -b test', 'qqq ñandú\ntwo'), seen);
    check(
        'says that it was sent',
        await shows('✓ Sent', 'Enter sends') && await hides('ñandú'),
        await see());
    agent.input('my draft');
    await s.send(pane, 'keep me\r');
    check(
        'does not send into a draft',
        await shows('There is a draft', 'keep me') && nothingSent(),
        await see());
    agent
      ..input()
      ..front(1);
    await s.send(pane, '\r');
    check('does not send to another program',
        await shows('Another program is open') && nothingSent(), await see());
    agent.ask('make fourth-test');
    const approve = '✓ Approve ', reject = '✗ Reject ';
    check(
        'offers to answer',
        await until(() async {
          final now = await see();
          return now.contains(approve) && now.contains(reject);
        }, 14),
        await see());
    await s.send(pane, '\r');
    check('does not send while it asks',
        await shows('waits for an answer first') && nothingSent(), await see());
    check('the buttons come back', await shows(reject), await see());
    await s.click(pane, approve, times: 2);
    await shows('Yes, approve');
    await pause(1000);
    check('a double click does not approve',
        await shows('Approve this once?') && nothingSent(), await see());
    await s.click(pane, 'Cancel');
    check('can go back', await shows(reject), await see());
    await s.click(pane, approve);
    await shows('Yes, approve');
    final asking = File('$folder/screen').readAsStringSync();
    agent.screen(asking.replaceAll('fourth-test', 'other-thing'));
    await s.click(pane, 'Yes, approve');
    check('does not approve something else',
        await shows('no longer the same') && nothingSent(), await see());
    agent.screen(asking);
    await shows(approve);
    await s.click(pane, approve);
    await shows('Yes, approve');
    await s.click(pane, 'Yes, approve');
    check('approves once', await sent('send -b test', agent.yes), seen);
    agent.approve();
    check('the buttons go away', await hides('Reject'), await see());
    agent.ask('make fifth-test');
    await shows('fifth-test', reject);
    await s.click(pane, reject);
    check('rejects', await sent('send -b test', '\x1B'), seen);
    agent
      ..deny()
      ..input();
    await hides('is waiting');
    await s.click(pane, 'keep me');
    await s.send(pane, '\x15');
    await shows('Enter sends');
    await s.send(pane, '\x1B');
    check('Esc leaves the line', await shows(hint), await see());

    await _whole(name, folder, agent, check, open);

    final item = File('$folder/pop/item.json')..createSync(recursive: true);
    item.writeAsStringSync(jsonEncode({
      'parts': [
        {'kind': 'agent', 'text': 'Large text to copy'}
      ],
      'images': <String>[],
      'agent': agent.name,
    }));
    final large =
        await open('popup $name', ['popup', item.path], config(folder));
    try {
      Future<bool> has(String word) =>
          until(() async => (await large.screen(large.first)).contains(word));
      await has('Large text');
      await large.drag(large.first, 'Large text', 'to copy');
      check(
          'the pop-up copies too',
          await copied('Large text to copy') &&
              await has('18 characters copied'),
          seen);
    } finally {
      await large.kill();
    }

    File('$folder/gone').createSync();
    check(
        'closes when the agent is gone',
        await until(
            () async =>
                await s.pane('') == null || (await see()).trim().isEmpty,
            20));
  } catch (e) {
    // One bad run must not hide the others.
    check('ran to the end', false, '$e\n${await see()}');
  } finally {
    if (agent.process != pid) Process.killPid(agent.process);
    if (!keep) {
      await s.kill();
      Directory(folder).deleteSync(recursive: true);
    }
  }
  return check;
}

/// Messages that Claude Code has not read yet.
Future<void> _queue(
    ClaudeAgent agent,
    Checks check,
    Future<String> Function() see,
    Future<bool> Function(String, [String, String]) shows) async {
  agent
    ..queue('enqueue', '<task-notification>hidden</task-notification>')
    ..queue('enqueue', 'Then water the fern')
    ..queue('enqueue', 'And feed the cat');
  check(
      'shows queued messages',
      await shows('Then water the fern', 'And feed the cat') &&
          count(await see(), 'queued') == 2 &&
          !(await see()).contains('hidden'),
      await see());
  agent
    ..queue('remove', 'Then water the fern')
    ..queued('Then water the fern');
  check(
      'a message that was read is not queued',
      await until(() async {
        final now = await see();
        return count(now, 'queued') == 1 && count(now, 'water the fern') == 1;
      }),
      await see());
  agent
    ..queue('dequeue')
    ..queue('dequeue')
    ..user('And feed the cat');
  check(
      'nor one that starts a turn',
      await until(() async {
        final now = await see();
        return !now.contains('queued') && count(now, 'feed the cat') == 1;
      }),
      await see());
  agent.queue('enqueue', 'Never mind this');
  await shows('Never mind this');
  agent.queue('popAll', 'Never mind this');
  check('nor one that goes back to the input',
      await until(() async => !(await see()).contains('Never mind')));
  agent
    ..queued('<notice>machine-made</notice>', 'task-notification')
    ..say('After the notice.');
  check(
      'skips notices nobody typed',
      await shows('After the notice') &&
          !(await see()).contains('machine-made'),
      await see());
}

/// A second sidebar, with the translator of Apple and an editor.
Future<void> _whole(
    String name,
    String folder,
    Agent agent,
    Checks check,
    Future<Session> Function(String, List<String>, Map<String, Object?>)
        open) async {
  for (var i = 0; i < 20; i++) {
    agent.say('Filler $i');
  }
  final far = await open('whole $name', [
    'sidebar',
    'test',
    'messages'
  ], {
    ...config(folder),
    'editor': '$folder/bin/editor',
    'translator': 'apple',
    'helper': '$folder/bin/translate',
    'explain': false,
  });
  final pane = far.first;
  Future<String> see() => far.screen(pane);
  Future<bool> shows(String word, [String also = '']) => until(() async {
        final now = await see();
        return now.contains(word) && now.contains(also);
      });
  Future<bool> hides(String word) =>
      until(() async => !(await see()).contains(word));
  String read(String file) {
    final f = File('$folder/$file');
    return f.existsSync() ? f.readAsStringSync() : '';
  }

  try {
    await shows('Translate');
    await far.click(pane, 'Translate');
    await shows('Français');
    await far.click(pane, 'English');
    check('shows what is being translated',
        await shows('Filler 19', 'translating…'), await see());
    check('shows the translation',
        await shows('EN Filler 19') && await hides('ranslating'), await see());
    await pause(1000);
    final log = read('translated');
    check('translates the last 20 messages only',
        count(log, '\n') == 20 && log.contains('"Filler 0"'), log);
    agent.user('A new one of mine');
    check('translates a new message of yours',
        await shows('EN A new one of mine'), await see());
    await far.send(pane, 'g');
    check('translates what comes into view',
        await shows('EN Please find the green lamp'), await see());
    await far.send(pane, 'G');
    agent
      ..run('echo edit-me', 'edited-output')
      ..run('echo next-one', 'more-output');
    await far.click(pane, 'Tools');
    await shows('next-one');
    check(
        'calls in a row stay together',
        RegExp(r'edit-me[^\n]*\n[^\n]*next-one').hasMatch(await see()),
        await see());
    check(
        'does not translate tools',
        !(await see()).contains('EN echo') &&
            !read('translated').contains('edit-me'));
    await far.click(pane, 'edit-me', times: 2);
    check(
        'opens a tool call in the editor',
        await until(() async =>
            read('edited').contains('command.sh\necho edit-me') &&
            read('edited').contains('output.txt\nedited-output')),
        read('edited'));
    final opened = File(read('edited').split('\n').first);
    check('deletes its files', await until(() async => !opened.existsSync(), 6),
        opened.path);
    await until(() async => await far.pane('agent popup') == null, 4);
    await far.click(pane, 'Tools');
    await hides('next-one');
    await far.click(pane, 'English');
    await shows('✓ English');
    await far.click(pane, 'Original');
    await far.send(pane, 'Gqq');
    await pause(1200);
    check('q alone does not close it', (await see()).contains('Translate'));
    await far.send(pane, 'qqq');
    check('qqq closes it', await hides('Translate'));
  } finally {
    await far.kill();
  }
}

// Real agents.

Future<Checks> live(String name, {required bool keep}) async {
  final check = Checks('$name live');
  final folder = temporary('agent-sidebar-live-');
  Process.runSync('git', ['init', '-q', folder]);
  final claude = name == 'claude';
  final s = await Session.start('e2e live $name', folder, [
    whichProgram(name),
    if (claude) ...[
      ...['--permission-mode', 'default', '--model', 'haiku'],
      ...['--strict-mcp-config', '--setting-sources', 'user'],
    ] else ...[
      ...['-c', 'projects."$folder".trust_level="trusted"'],
      ...['-c', 'approvals_reviewer="user"'],
      // Hooks of the user can ask for a review, which the test must not answer.
      ...['-c', 'features.hooks=false'],
      ...['-c', 'check_for_update_on_startup=false'],
      ...['-a', 'on-request', '-s', 'read-only'],
    ],
  ]);
  final agent = s.first;
  Future<String> own() => s.screen(agent);
  Future<bool> blocked() async =>
      (await rex(['block', 'call', '-s', s.id, '-b', agent, 'program_status']))
          .contains('"blocked"');
  try {
    if (!check(
        'the agent starts', await _ready(s, claude: claude), await own())) {
      return check;
    }
    await rex([
      ...['do', '-s', s.id, '-e', split, '--args'],
      jsonEncode({
        'anchor': agent,
        'command': [
          ...sidebar,
          ...['sidebar', agent, 'messages', '--config'],
          jsonEncode(config(folder, 'haiku')),
        ],
      }),
    ]);
    check('opens next to the agent',
        await until(() async => await s.pane('e2e sidebar') != null));
    final bar = (await s.pane('e2e sidebar'))!;
    Future<String> see() => s.screen(bar);
    Future<bool> shows(String word, int seconds) =>
        until(() async => (await see()).contains(word), seconds);

    /// Writes to the agent in the sidebar.
    Future<bool> tell(String text) async {
      final ready = await shows('Message ', 15);
      await s.click(bar, ready ? 'Message ' : 'Enter sends');
      await shows('Enter sends', 5);
      await s.send(bar, text);
      await pause(500);
      await s.send(bar, '\r');
      return shows('✓ Sent', 8);
    }

    // Codex tries its sandbox first, and does not always ask by itself.
    final how =
        claude ? '' : ' Request approval to run it outside the sandbox.';
    check(
        'sends a message',
        await tell(
            'Run exactly this command and nothing else: touch first.txt .'
            '$how After it, answer only with the word pineapple.'),
        '${await see()}\n${await own()}');
    if (!check('asks for permission', await until(blocked, 45), await own())) {
      return check;
    }
    check('shows the request',
        await shows('asks to', 15) && await shows('first.txt', 5), await see());
    check('explains it',
        await shows('In short', 40) && await shows('Careful', 5), await see());
    await shows('✓ Approve ', 5);
    await s.click(bar, '✓ Approve ');
    await shows('Yes, approve', 5);
    await s.click(bar, 'Yes, approve');
    check('shows that it was approved', await shows('✓ Approved', 10),
        '${await see()}\n${await own()}');
    check(
        'shows the answer',
        await until(
            () async =>
                (await see()).split('Approved').last.contains('pineapple'),
            40),
        await see());
    check('the command ran', File('$folder/first.txt').existsSync());
    await pause(1500);
    await s.send(bar, '\x1B');
    check('sends another message',
        await tell('Now run exactly: touch second.txt .$how'), await see());
    if (!check('asks again', await until(blocked, 45), await own())) {
      return check;
    }
    check(
        'shows the second request',
        await until(
            () async =>
                (await see()).split('asks to').last.contains('second.txt'),
            20),
        await see());
    await shows('✗ Reject ', 10);
    await s.click(bar, '✗ Reject ');
    check('shows that it was denied', await shows('✗ Denied', 12),
        '${await see()}\n${await own()}');
    check('the denied command did not run',
        !File('$folder/second.txt').existsSync());
  } catch (e) {
    check('ran to the end', false, e);
  } finally {
    if (!keep) {
      await s.kill();
      await pause(1500);
      _removeConversations(folder);
      Directory(folder).deleteSync(recursive: true);
    }
  }
  return check;
}

/// Goes through the first screens of an agent. False if it does not get to
/// the line where the user writes.
Future<bool> _ready(Session s, {required bool claude}) async {
  final agent = s.first, sign = claude ? '❯' : 'Ask Codex';
  var calm = 0;
  for (var i = 0; i < 25; i++) {
    final text = await s.screen(agent);
    if (text.contains(RegExp('rust this folder|o you trust'))) {
      if (claude && !text.contains(RegExp(r'❯ (1\. )?Yes'))) {
        await s.send(agent, '\x1B[B');
        await pause(500);
        if (!(await s.screen(agent)).contains(RegExp('❯.*Yes'))) continue;
      }
      await s.send(agent, '\r');
    } else if (text.contains('Hooks need review')) {
      return false; // an answer here would change the settings of the user
    } else if (text.contains(sign) && calm > 3) {
      break;
    }
    // A dialog can still come over the first screen.
    calm = text.contains(sign) ? calm + 1 : 0;
    await pause(1000);
  }
  final text = await s.screen(agent);
  return text.contains(sign) &&
      !text.contains(RegExp('Update available|Hooks need review|t trust all'));
}

/// Deletes only the conversations that ran in the folder of the test.
void _removeConversations(String folder) {
  final home = env['HOME'];
  final project = Directory('$home/.claude/projects/'
      '${folder.replaceAll(RegExp('[^A-Za-z0-9]'), '-')}');
  if (project.path.contains('agent-sidebar-live-') && project.existsSync()) {
    project.deleteSync(recursive: true);
  }
  final day =
      DateTime.now().toIso8601String().substring(0, 10).replaceAll('-', '/');
  final sessions = Directory('$home/.codex/sessions/$day');
  if (!sessions.existsSync()) return;
  for (final file in sessions.listSync().whereType<File>()) {
    if (!file.path.endsWith('.jsonl')) continue;
    try {
      final first = jsonDecode(file.readAsLinesSync().first) as Map;
      if ((first['payload'] as Map)['cwd'] == folder) file.deleteSync();
    } catch (_) {
      // Another conversation, or not one at all. It stays.
    }
  }
}

/// Deletes what Codex noted in its settings about the folders of the test.
void _removeTrust() {
  final home = env['CODEX_HOME'] ?? '${env['HOME']}/.codex';
  final file = File('$home/config.toml');
  if (!file.existsSync()) return;
  final old = file.readAsStringSync();
  final trust = RegExp(r'\[projects\."[^"\n]*/agent-sidebar-live-[^"\n]*"\]\n'
      r'trust_level = "trusted"\n\n?');
  if (trust.hasMatch(old)) file.writeAsStringSync(old.replaceAll(trust, ''));
}

Future<void> main(List<String> words) async {
  const known = [
    'replay',
    'live',
    'all',
    'claude',
    'codex',
    '--keep',
    '--source'
  ];
  if (words.any((w) => !known.contains(w))) {
    stderr.writeln('Use: dart run tool/e2e.dart [replay|live|all] '
        '[claude|codex] [--source] [--keep]');
    exit(2);
  }
  realRex = whichProgram('rex');
  if (realRex.isEmpty || (await rex(['ls'])).isEmpty) {
    stderr.writeln('These tests need Rex, with its server running.');
    exit(2);
  }
  sidebar = words.contains('--source')
      ? [Platform.resolvedExecutable, '$root/dart/bin/agent_sidebar.dart']
      : ['$root/bin/agent-sidebar'];
  final keep = words.contains('--keep'), all = words.contains('all');
  final agents = ['claude', 'codex'].where(words.contains).toList();
  if (agents.isEmpty) agents.addAll(['claude', 'codex']);
  final isLive = all || words.contains('live');
  final watch = Stopwatch()..start();
  final done = await Future.wait([
    for (final agent in agents) ...[
      if (all || !isLive || words.contains('replay')) replay(agent, keep: keep),
      if (isLive) live(agent, keep: keep),
    ],
  ]);
  if (isLive) _removeTrust();
  var failed = 0;
  for (final c in done) {
    for (final (what, seen) in c.failed) {
      failed++;
      final lines = seen.split('\n').where((l) => l.trim().isNotEmpty);
      print('\n--- ${c.name}: $what\n${lines.join('\n')}');
    }
  }
  print('\n${done.fold(0, (n, c) => n + c.total)} checks, $failed failed, '
      '${watch.elapsed.inSeconds} s');
  exit(failed == 0 ? 0 : 1);
}
