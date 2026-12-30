/// Text that the user selects with the mouse.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'text.dart';

/// A place in the rows: row and column, both from 0.
typedef Place = (int row, int column);

final _piece =
    RegExp('\x1B\\[[0-9;]*[mK]|\x1B\\]8;;[^\x1B]*\x1B\\\\|[^\x1B]+|\x1B');
final _goesOn = RegExp('\x1B\\[90([012])m(?:\x1B\\[[0-9;]*[mK])*\$');
final _gutter = RegExp(r'^(\s*)[▌▎] ?'), _start = RegExp(r'^[\s▌▎]+');

/// A cell of an icon or an image.
const _picture = 0x10EEEE;

String _plain(String row) => [
      for (final m in _piece.allMatches(row))
        if (!m[0]!.startsWith('\x1B')) m[0]
    ].join();

/// The part of a row between two columns, with spaces in place of icons.
String _slice(String row, int from, int to) {
  final out = StringBuffer();
  var column = 0, inside = false;
  for (final rune in _plain(row).runes) {
    final w = runeWidth(rune);
    if (w > 0) inside = column + w > from && column <= to && rune != _picture;
    if (inside) {
      out.writeCharCode(rune);
    } else if (rune == _picture && column >= from && column <= to) {
      out.write(' ');
    }
    column += w;
  }
  return out.toString();
}

int _indent(String line) => line.length - line.trimLeft().length;

/// The text from column [from] of the first row to column [to] of the last
/// one. Rows that only the width of the pane separates become one line, and
/// the margin of the sidebar goes away.
String selectedText(List<String> rows, int from, int to, int columns) {
  final lines = <String>[];
  var margin = 0;
  String? before;
  for (final (i, row) in rows.indexed) {
    final part =
        _slice(row, i == 0 ? from : 0, i == rows.length - 1 ? to : 1 << 30);
    final how = before == null ? null : _goesOn.firstMatch(before)?[1];
    before = row;
    if (how == '1') {
      lines.last += part.substring(min(margin, _indent(part)));
      continue;
    }
    margin = _indent(_plain(row));
    if (margin > columns ~/ 3) margin = 0;
    if (how == '0' || how == '2') {
      lines.last =
          '${lines.last.trimRight()}${how == '0' ? ' ' : ''}${part.replaceFirst(_start, '')}';
    } else {
      lines.add(part);
    }
  }
  for (var i = 0; i < lines.length; i++) {
    lines[i] = lines[i].replaceFirstMapped(_gutter, (m) => m[1]!).trimRight();
  }
  if (from > 0) lines[0] = lines[0].trimLeft();
  final indents = [
    for (final line in lines.skip(from > 0 ? 1 : 0))
      if (line.isNotEmpty) _indent(line)
  ];
  final cut = indents.isEmpty ? 0 : indents.reduce(min);
  for (var i = from > 0 ? 1 : 0; i < lines.length; i++) {
    if (lines[i].isNotEmpty) lines[i] = lines[i].substring(cut);
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  while (lines.isNotEmpty && lines.first.isEmpty) {
    lines.removeAt(0);
  }
  return lines.join('\n');
}

/// [row] with the text between two columns marked.
String marked(String row, int from, int to) {
  final out = StringBuffer();
  var column = 0, on = false, text = false;
  for (final m in _piece.allMatches(row)) {
    final piece = m[0]!;
    if (piece.startsWith('\x1B')) {
      out.write(piece);
      if (on && piece.endsWith('m')) out.write('\x1B[7m');
      continue;
    }
    for (final rune in piece.runes) {
      final w = runeWidth(rune);
      if (w > 0) {
        text = text || rune != 32 && rune != _picture;
        final now =
            text && rune != _picture && column + w > from && column <= to;
        if (now != on) out.write(now ? '\x1B[7m' : '\x1B[27m');
        on = now;
      }
      out.writeCharCode(rune);
      column += w;
    }
  }
  if (on) out.write('\x1B[27m');
  return out.toString();
}

/// Puts [text] on the clipboard. True if that worked.
Future<bool> copyText(String text) async {
  if (Platform.isMacOS) {
    try {
      final p = await Process.start('pbcopy', const [],
          environment: const {'LC_ALL': 'en_US.UTF-8'});
      p.stdin.add(utf8.encode(text));
      await p.stdin.close();
      return await p.exitCode == 0;
    } on Exception {
      return false;
    }
  }
  stdout.write('\x1B]52;c;${base64Encode(utf8.encode(text))}\x1B\\');
  return true;
}
