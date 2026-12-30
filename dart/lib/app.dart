/// The sidebar and the pop-up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'config.dart';
import 'explain.dart' show spanishHeadings;
import 'images.dart';
import 'item.dart';
import 'pager.dart';
import 'reader.dart';
import 'render.dart';
import 'services.dart';
import 'text.dart';

/// Whether the messages show in the other language. A file keeps the choice
/// for all sidebars.
class Language {
  Language(this.config) : _switch = File('${config.data}/translate') {
    on = config.language.isNotEmpty && _switch.existsSync();
  }

  final Config config;
  final File _switch;
  late bool on;

  void toggle() {
    on = !on;
    if (on) {
      _switch.createSync(recursive: true);
    } else if (_switch.existsSync()) {
      _switch.deleteSync();
    }
  }

  String say(String text) {
    final words = on ? labels[config.language] : null;
    return words?[text] ?? text;
  }
}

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
  var icons = loadIcons(config);
  final renderer = Renderer(icons: icons.keys.toSet(), say: language.say);
  final end = Completer<void>();
  late final Translator translator;

  // Claude also translates its own explanations. The words of a warning
  // matter too much for a translator that does not know technical terms.
  late final Translator explained;
  var cache = <(Item, String), List<Row>>{};

  /// The item as it shows, translated if that is ready.
  Item shown(Item item) {
    final by = item.kind == Kind.approval ? explained : translator;
    var text = language.on ? by.known[item.text] : null;
    if (text != null && item.kind == Kind.approval && config.language == 'es') {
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
      items = [Item(Kind.note, language.say('Nothing to show for this pane yet.'))];
    }
    final old = cache, rows = <Row>[], first = <Item, int>{};
    cache = {};
    for (final item in items) {
      final now = shown(item), key = (item, now.text + now.answer);
      first[item] = rows.length;
      rows.addAll(cache[key] = old[key] ??
          [
            for (final line in renderer.render(now, columns).followedBy(['']))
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
    var note = language.say(reader.note).replaceFirst('Claude', agentName);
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
        ('tools', language.say(reader.withTools ? ' Hide tools ' : ' Show tools ')),
      if (!onlyTools && config.language.isNotEmpty)
        ('language', language.on
            ? ' English '
            : ' ${languages[config.language]?.$2 ?? config.language} '),
    ];
    final changed = note != pager.note ||
        hint != pager.hint ||
        buttons.toString() != pager.buttons.toString();
    pager
      ..note = note
      ..hint = hint
      ..buttons = buttons;
    return changed;
  }

  /// Asks for the messages in view, the newest first, and a few above.
  void translate() {
    if (!language.on) return;
    final from = max(0, pager.top - pager.height);
    final to = min(pager.rows.length, pager.top + pager.height);
    final messages = <String>{}, requests = <String>{};
    for (var i = to - 1; i >= from; i--) {
        if (pager.rows[i].$2 case final item?
            when !item.isTool && item.kind != Kind.note && item.text.trim().isNotEmpty) {
          (item.kind == Kind.approval ? requests : messages).add(item.text);
        }
    }
    translator.want(messages);
    explained.want(requests);
  }

  void update({bool fresh = false}) {
    final changed = bar();
    if (changed || fresh) refresh(fresh: fresh);
    translate();
    if (bar()) pager.draw();
  }

  void ready() {
    refresh();
    update();
  }

  translator = Translator.of(config, ready);
  explained = config.explain ? ClaudeTranslator(config, ready) : translator;

  Future<void> popUp(Item item) async {
    final (parts, images) = reader.expanded(shown(item));
    final folder = await Directory.systemTemp.createTemp('agent-sidebar-');
    final file = File('${folder.path}/item.json');
    await file.writeAsString(jsonEncode({'parts': parts, 'images': images, 'agent': agentName}));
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
        final help = config.help[language.on ? config.language : 'en'] ??
            config.help['en'];
        if (help != null) popUp(Item(Kind.agent, help));
      case Press(button: 'tools'):
        reader.withTools = !reader.withTools;
        update(fresh: true);
      case Press():
        language.toggle();
        for (final t in {translator, explained}) {
          if (!language.on) t.stop();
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
    await reader.checkStatus(refresh, translated: language.on);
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
  final parts = [for (final p in data['parts'] as List) Item.fromJson(p as Map<String, dynamic>)];
  final pictures = [for (final i in data['images'] as List) Picture.read(i as String)];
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
void printTranscript(File file, Config config, {required bool tools, required bool only}) {
  final reader = Reader('', config, onlyTools: only)
    ..withTools = tools
    ..open(file);
  final language = Language(config);
  final renderer = Renderer(say: language.say);
  for (final item in reader.shown) {
    for (final line in renderer.render(item, 80)) {
      stdout.writeln(line);
    }
    stdout.writeln();
  }
}
