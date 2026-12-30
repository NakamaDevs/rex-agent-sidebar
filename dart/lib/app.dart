/// The sidebar and the pop-up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'composer.dart';
import 'config.dart';
import 'editor.dart';
import 'explain.dart' show spanishHeadings;
import 'images.dart';
import 'item.dart';
import 'pager.dart';
import 'pane.dart';
import 'reader.dart';
import 'render.dart';
import 'services.dart';
import 'text.dart';

/// The language that all messages show in, or the original ones. A file keeps
/// the choice for all sidebars.
class Language {
  Language(this.config) : _choice = File('${config.data}/translate') {
    if (!_choice.existsSync()) return;
    final chosen = _choice.readAsStringSync().trim();
    // Up to version 0.3 the file was empty, for the one language there was.
    code = chosen.isEmpty ? config.language : chosen;
    if (!config.choices.contains(code)) code = '';
  }

  final Config config;
  final File _choice;

  /// Such as "es". Empty for the original messages.
  String code = '';
  bool get on => code.isNotEmpty;

  void choose(String to) {
    code = to;
    if (on) {
      _choice
        ..createSync(recursive: true)
        ..writeAsStringSync('$code\n');
    } else if (_choice.existsSync()) {
      _choice.deleteSync();
    }
  }

  String say(String text) => labels[code]?[text] ?? text;
}

/// The lines of one of the [items] that the sidebar shows, with the empty
/// line that separates it from the next one. Calls in a row stay together.
List<String> _lines(Reader reader, Renderer renderer, List<Item> items, int i,
    Item now, int columns,
    {bool waiting = false}) {
  if (reader.onlyTools || now.kind != Kind.call) {
    return [...renderer.render(now, columns, waiting: waiting), ''];
  }
  final last = i + 1 == items.length || items[i + 1].kind != Kind.call;
  return [
    renderer.brief(now, columns, failed: reader.failed(now)),
    if (last) ''
  ];
}

/// How many of the last messages are translated.
const _translated = 20;

/// The name of a language, in that language.
String nameOf(String code) => languages[code]?.$2 ?? code;

/// How this program starts itself again: compiled, or from source.
List<String> get _self {
  final program = Platform.resolvedExecutable;
  return program.split('/').last.startsWith('dart')
      ? [program, Platform.script.toFilePath()]
      : [program];
}

const _openPopup = '''
local _, err = rex.session.new_layer{
  bounds = { 0.06, 0.06, 0.88, 0.88 }, focus = true,
  layout = rex.layout.block{
    flavor = "com.superlogical.terminal.shell", label = "agent popup",
    options = { command = rex.args.command } } }
if err ~= nil then error(err, 0) end
''';

Future<void> runSidebar(String block, Config config,
    {required bool onlyTools}) async {
  final reader = Reader(block, config, onlyTools: onlyTools);
  final language = Language(config);
  final pager = Pager(say: language.say);
  final write = config.write && !onlyTools;
  if (write) pager.composer = Composer();
  // When the agent asked what the user is about to approve, or has answered.
  String? confirming, answered;
  final sinceApprove = Stopwatch();
  var icons = loadIcons(config);
  final renderer = Renderer(icons: icons.keys.toSet(), say: language.say);
  final end = Completer<void>();

  // One for each language that was chosen, so that a change back is quick.
  final translators = <String, (Translator, Translator)>{};
  late Translator translator;

  // Claude also translates its own explanations. The words of a warning
  // matter too much for a translator that does not know technical terms.
  late Translator explained;
  var cache = <(Item, String), List<Row>>{};

  /// Whether the translation of [item] is on its way.
  bool waits(Item item) =>
      language.on &&
      !item.isTool &&
      (item.kind == Kind.approval ? explained : translator)
          .busy
          .contains(item.text);

  /// The item as it shows, translated if that is ready.
  Item shown(Item item) {
    final by = item.kind == Kind.approval ? explained : translator;
    var text = language.on ? by.known[item.text] : null;
    if (text != null && item.kind == Kind.approval && language.code == 'es') {
      text = spanishHeadings(text);
    }
    return item.isTool || text == null ? item : item.copy(text: text);
  }

  void refresh({bool fresh = false}) {
    if (fresh) {
      cache = {};
      icons = loadIcons(config);
      stdout.write(icons.values.join());
    }
    final wide = pager.columns, columns = (wide - 1).clamp(20, 120);
    var items = reader.shown;
    if (items.isEmpty) {
      items = [
        Item(Kind.note, language.say('Nothing to show for this pane yet.'))
      ];
    }
    final old = cache, rows = <Row>[], first = <Item, int>{};
    cache = {};
    for (final (i, item) in items.indexed) {
      final now = shown(item), waiting = waits(item);
      final last = i + 1 == items.length || items[i + 1].kind != Kind.call;
      final key =
          (item, '${now.text}${now.answer}$waiting$last${reader.failed(item)}');
      first[item] = rows.length;
      rows.addAll(cache[key] = old[key] ??
          [
            for (final line in _lines(reader, renderer, items, i, now, columns,
                waiting: waiting))
              for (final row in fold(line, wide)) (row, item)
          ]);
    }
    // Keep the first message in view that is still there in its place. It
    // can be gone, when it was a tool call or an old message.
    if (!pager.follow) {
      for (var i = pager.top; i < pager.rows.length; i++) {
        final item = pager.rows[i].$2, at = first[item];
        if (at == null) continue;
        var above = 0;
        if (i == pager.top) {
          while (above < i && identical(pager.rows[i - above - 1].$2, item)) {
            above++;
          }
        }
        pager.top = at + above;
        break;
      }
    }
    pager
      ..rows = rows
      ..draw();
  }

  /// Sets the bottom row. True if it changed.
  bool bar() {
    String named(String text) =>
        language.say(text).replaceFirst('Claude', agentName);
    final open =
        write && reader.waitsFor?.$2 != answered ? reader.waitsFor : null;
    if (confirming != open?.$2) confirming = null;
    final sure = confirming != null;
    final actions = [
      if (open != null && !sure) ...[
        Button('approve', language.say(' ✓ Approve '), color: Button.green),
        Button('reject', language.say(' ✗ Reject '), color: Button.red),
      ],
      if (sure) Button('cancel', language.say(' Cancel ')),
    ];
    // Far from the first button, so that a double click cannot approve.
    final last = sure
        ? Button('approve once', language.say(' Yes, approve '),
            color: Button.green)
        : null;
    pager.composer
      ?..hint = named('Message Claude…')
      ..activeHint =
          language.say('Enter sends · ⌥ Enter new line · Esc leaves');
    var note = named(open == null
        ? reader.note
        : reader.note.replaceFirst(' Answer in its pane.', ''));
    if (note.isEmpty && language.on) {
      note = translator.problem.isNotEmpty
          ? translator.problem
          : translator.busy.isEmpty && explained.busy.isEmpty
              ? ''
              : language.say('Translating…');
    }
    final hint = config.key + language.say(' show/hide · customize');
    final buttons = [
      if (!onlyTools)
        Button('tools', language.say(' Tools '), on: reader.withTools),
      if (!onlyTools && config.choices.isNotEmpty)
        Button('language',
            language.on ? ' ${nameOf(language.code)} ' : ' Translate ',
            on: language.on),
    ];
    final changed = note != pager.note ||
        hint != pager.hint ||
        buttons.join() != pager.buttons.join() ||
        '$actions$last' != '${pager.actions}${pager.last}';
    pager
      ..actions = actions
      ..last = last
      ..question = sure ? language.say('Approve this once?') : ''
      ..note = note
      ..hint = hint
      ..buttons = buttons;
    return changed;
  }

  /// Asks for the messages in view, and for the last ones, the newest first.
  /// True if some are new.
  bool translate() {
    if (!language.on) return false;
    bool hasWords(Item i) =>
        !i.isTool && i.kind != Kind.note && i.text.trim().isNotEmpty;
    final last = {
      for (final (_, item) in pager.rows.skip(pager.top).take(pager.height))
        if (item != null && hasWords(item)) item,
    }
        .toList()
        .reversed
        .followedBy(reader.shown.reversed.where(hasWords).take(_translated))
        .toList();
    Iterable<String> texts({required bool requests}) => [
          for (final item in last)
            if ((item.kind == Kind.approval) == requests) item.text
        ];
    return translator.want(texts(requests: false)) |
        explained.want(texts(requests: true));
  }

  void update({bool fresh = false}) {
    final changed = bar();
    if (changed || fresh) refresh(fresh: fresh);
    final asked = translate(), noted = bar();
    if (asked) {
      refresh();
    } else if (noted) {
      pager.draw();
    }
  }

  void ready() {
    refresh();
    update();
  }

  void useLanguage() {
    (translator, explained) = translators[language.code] ??= () {
      final by = Translator.of(config, language.code, ready);
      return (
        by,
        config.explain ? ClaudeTranslator(config, language.code, ready) : by
      );
    }();
  }

  useLanguage();

  Future<void> popUp(Item item) async {
    final (parts, images) = reader.expanded(shown(item));
    final folder = await Directory.systemTemp.createTemp('agent-sidebar-');
    final file = File('${folder.path}/item.json');
    await file.writeAsString(
        jsonEncode({'parts': parts, 'images': images, 'agent': agentName}));
    final args = {
      'command': [..._self, 'popup', file.path, '--config', config.source]
    };
    try {
      final r = await Process.run(
          'rex', ['do', '-e', _openPopup, '--args', jsonEncode(args)]);
      if (r.exitCode == 0) return;
    } on ProcessException {
      // Removed below.
    }
    await folder.delete(recursive: true);
  }

  void warn(String problem) =>
      pager.warn(language.say(problem).replaceFirst('Claude', agentName));

  Future<void> answer({required bool approve}) async {
    final open = reader.waitsFor;
    if (open == null || open.$2 == answered) return;
    answered = open.$2; // the buttons go away
    update();
    final problem = await answerRequest(block, open.$1, open.$2,
        approve: approve, codex: reader.isCodex);
    if (problem == null) return;
    if (answered == open.$2) answered = null;
    update();
    warn(problem);
  }

  var sending = false;
  Future<void> send(String text) async {
    if (sending) return;
    sending = true;
    final problem = await sendMessage(block, text);
    sending = false;
    if (problem != null) return warn(problem);
    if (pager.composer?.text == text) pager.composer?.clear();
    pager
      ..follow = true
      ..tell(language.say('✓ Sent'));
  }

  pager.open();
  if (await reader.followSession()) reader.readNew();
  update(fresh: true);

  pager.resized.listen((_) => update(fresh: true));
  pager.events.listen((event) {
    switch (event) {
      case Quit(:final escape):
        // Esc does nothing here, so that it cannot close the sidebar by
        // accident.
        if (!escape && !end.isCompleted) end.complete();
      case Open(:final item) when item.kind != Kind.note:
        popUp(item);
      case Press(button: 'help'):
        final help = config.help[language.on ? language.code : 'en'] ??
            config.help['en'];
        if (help != null) popUp(Item(Kind.agent, help));
      case Send(:final text):
        send(text);
      case Press(button: 'approve'):
        confirming = reader.waitsFor?.$2;
        sinceApprove
          ..reset()
          ..start();
        update();
      // The second click of a double click on Approve lands here.
      case Press(button: 'cancel') when sinceApprove.elapsedMilliseconds > 500:
        confirming = null;
        update();
      case Press(button: 'approve once')
          when confirming != null && confirming == reader.waitsFor?.$2:
        answer(approve: true);
      case Press(button: 'reject'):
        answer(approve: false);
      case Press(button: 'tools'):
        reader.withTools = !reader.withTools;
        update(fresh: true);
      case Press(button: 'language'):
        String line(String code, String name) =>
            ' ${code == language.code ? '✓' : ' '} $name ';
        pager
          ..menu = [
            ('to:', line('', language.say('Original'))),
            for (final code in config.choices)
              ('to:$code', line(code, nameOf(code))),
          ]
          ..draw();
      case Press(:final button) when button.startsWith('to:'):
        translator.stop();
        explained.stop();
        language.choose(button.substring(3));
        useLanguage();
        for (final t in {translator, explained}) {
          t
            ..failed.clear()
            ..problem = '';
        }
        update(fresh: true);
      default:
    }
  });
  final read = Timer.periodic(const Duration(milliseconds: 400), (_) {
    if (reader.readNew() | reader.settleRunning()) refresh();
    update();
  });
  var checking = false;
  final check = Timer.periodic(const Duration(seconds: 2), (_) async {
    if (checking) return;
    checking = true;
    if (await reader.followSession()) {
      pager.follow = true;
      update(fresh: true);
    }
    await reader.checkStatus(refresh, language: language.code);
    // The pane of the agent is gone.
    if (reader.failures >= 5 && !end.isCompleted) end.complete();
    checking = false;
  });

  await end.future;
  read.cancel();
  check.cancel();
  reader.dropExplanation();
  translator.stop();
  explained.stop();
  await pager.close();
}

/// Shows one item large. The sidebar wrote it to [path], which is private and
/// is deleted once read.
Future<void> runPopup(String path, Config config) async {
  final file = File(path);
  final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  await file.parent.delete(recursive: true);
  agentName = data['agent'] as String? ?? agentName;
  final parts = [
    for (final p in data['parts'] as List)
      Item.fromJson(p as Map<String, dynamic>)
  ];
  if (config.editor.isNotEmpty &&
      (data['images'] as List).isEmpty &&
      parts.isNotEmpty &&
      parts.every((p) => p.isTool) &&
      await openInEditor(config.editor, parts, view: config.view)) {
    return;
  }
  final pictures = [
    for (final i in data['images'] as List) Picture.read(i as String)
  ];
  final language = Language(config);
  final renderer = Renderer(maxLines: 50000, say: language.say);
  final pager = Pager(say: language.say)..follow = false;
  final end = Completer<void>();

  void layout() {
    final wide = pager.columns;
    final lines = ['$dim${language.say('  Esc to close')}$reset', ''];
    for (final (i, picture) in pictures.indexed) {
      if (picture == null || !showsImages) {
        lines.add('  This image could not be shown.');
      } else {
        final (commands, rows) = picture.place(100 + i, wide, pager.lines);
        stdout.write(commands);
        lines.addAll(rows);
      }
      lines.add('');
    }
    for (final item in parts) {
      lines
        ..addAll(renderer.render(item, min(wide - 2, 140)))
        ..add('');
    }
    pager
      ..rows = [
        for (final line in lines)
          for (final row in fold(line, wide)) (row, null)
      ]
      ..draw();
  }

  pager.open();
  layout();
  pager.resized.listen((_) => layout());
  pager.events.listen((event) {
    if (event is Quit && !end.isCompleted) end.complete();
  });
  await end.future;
  await pager.close();
}

/// Prints what a sidebar shows for a transcript, for tests.
void printTranscript(File file, Config config,
    {required bool tools, required bool only}) {
  final reader = Reader('', config, onlyTools: only)
    ..withTools = tools
    ..open(file);
  final language = Language(config);
  final renderer = Renderer(say: language.say);
  final items = reader.shown;
  for (final (i, item) in items.indexed) {
    _lines(reader, renderer, items, i, item, 80).forEach(stdout.writeln);
  }
}
