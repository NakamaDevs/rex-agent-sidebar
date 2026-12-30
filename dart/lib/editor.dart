/// Opens a tool call in the editor of the user.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'item.dart';
import 'text.dart';

final _number = RegExp(r'^ *\d+[→\t]', multiLine: true);

/// The files that show a call and its output: name and text. The name tells
/// the editor which colors to use.
List<(String, String)> editorFiles(List<Item> parts) {
  final files = <(String, String)>[];
  for (final item in parts) {
    final args = item.args is Map ? item.args as Map : {'input': item.args};
    final path = '${args['file_path'] ?? ''}', base = path.split('/').last;
    if (item.kind == Kind.result) {
      final read = item.name == 'Read' && !item.failed && base.isNotEmpty;
      files.add(read
          ? (base, clean(item.text.replaceAll(_number, '')))
          : (item.failed ? 'error.txt' : 'output.txt', clean(item.text)));
    } else if (args['command'] is String) {
      final about = oneLine('${args['description'] ?? ''}');
      files.add(('command.sh', '${about.isEmpty ? '' : '# $about\n'}${args['command']}'));
    } else if (args['old_string'] is String) {
      String marked(String mark, Object? text) =>
          '${text ?? ''}'.split('\n').map((line) => '$mark$line').join('\n');
      files.add(('change.diff', '--- $path\n+++ $path\n@@ @@\n'
          '${marked('-', args['old_string'])}\n${marked('+', args['new_string'])}'));
    } else if (args['content'] is String && base.isNotEmpty) {
      files.add((base, '${args['content']}'));
    } else {
      files.add(('input.json', const JsonEncoder.withIndent('  ').convert(args)));
    }
  }
  return files;
}

/// Leaves the files out of the list that some set-ups show as tabs, and gives
/// the call only the lines that it needs, so that the output has the rest.
const _layout = 'windo setlocal nobuflisted | if winnr("\$") > 1 | 1wincmd w | '
    'execute "resize" min([line("\$"), &lines / 3]) | wincmd b | endif';

/// Closes after q three times in a row. One q does nothing: it would start to
/// record a macro.
const _close = 'nnoremap <silent> <nowait> q :<C-u>let g:sidebar_q = '
    'get(g:, "sidebar_q", []) + [localtime()] <Bar> if len(g:sidebar_q) > 2 && '
    'g:sidebar_q[-1] - g:sidebar_q[-3] < 2 <Bar> qa! <Bar> endif<CR>';

/// The command that opens [files] to read, one above the other.
List<String> editorCommand(String editor, List<String> files) {
  final words = editor.split(' ').where((w) => w.isNotEmpty).toList();
  return [
    ...words,
    // Read only, no swap file or history, and qqq closes it.
    if (const {'nvim', 'vim'}.contains(words.first.split('/').last)) ...[
      '-R', '-n', '-i', 'NONE', '-o', '-c', _close, '-c', _layout,
    ],
    ...files,
  ];
}

/// Shows the parts in the editor until it closes. False if it did not start.
Future<bool> openInEditor(String editor, List<Item> parts) async {
  final folder = await Directory.systemTemp.createTemp('agent-sidebar-');
  void remove() {
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  }

  final closed = ProcessSignal.sighup.watch().listen((_) {
    remove();
    exit(0);
  });
  try {
    final paths = <String>[];
    for (final (i, (name, text)) in editorFiles(parts).indexed) {
      final file = File('${folder.path}/${i + 1}/$name');
      await file.create(recursive: true);
      await file.writeAsString('$text\n');
      paths.add(file.path);
    }
    final command = editorCommand(editor, paths);
    final process = await Process.start(command.first, command.sublist(1),
        mode: ProcessStartMode.inheritStdio);
    await process.exitCode;
    return true;
  } on ProcessException {
    return false;
  } finally {
    await closed.cancel();
    remove();
  }
}
