/// The line at the bottom where the user writes a message for the agent.
library;

import 'dart:convert';
import 'dart:math';

import 'text.dart';

class Composer {
  /// Whether the keys go to the text.
  bool active = false;

  /// Shown while there is no text: before a click, and after it.
  String hint = '', activeHint = '';

  List<int> _text = [];
  int _at = 0;

  String get text => String.fromCharCodes(_text);

  void clear() {
    _text = [];
    _at = 0;
  }

  /// Adds text at the cursor, without control characters.
  void insert(String added) {
    final runes = added
        .replaceAll(RegExp('\r\n?'), '\n')
        .replaceAll('\t', '    ')
        .runes
        .where((r) => r == 10 || r >= 32 && (r < 127 || r > 159))
        .toList();
    _text.insertAll(_at, runes);
    _at += runes.length;
  }

  /// Where the character before [at] starts. An accent or a part of an emoji
  /// goes with the character that it belongs to.
  int _before(int at) {
    if (at == 0) return 0;
    at--;
    while (at > 0 &&
        (runeWidth(_text[at]) == 0 && _text[at] != 10 ||
            _text[at - 1] == 0x200D)) {
      at--;
    }
    return at;
  }

  int _after(int at) {
    if (at >= _text.length) return at;
    at++;
    while (at < _text.length && _before(at + 1) < at) {
      at++;
    }
    return at;
  }

  int _wordBefore() {
    var at = _at;
    while (at > 0 && _text[at - 1] <= 32) {
      at--;
    }
    while (at > 0 && _text[at - 1] > 32) {
      at--;
    }
    return at;
  }

  int _wordAfter() {
    var at = _at;
    while (at < _text.length && _text[at] <= 32) {
      at++;
    }
    while (at < _text.length && _text[at] > 32) {
      at++;
    }
    return at;
  }

  int get _lineStart => _at == 0 ? 0 : _text.lastIndexOf(10, _at - 1) + 1;
  int get _lineEnd {
    final end = _text.indexOf(10, _at);
    return end < 0 ? _text.length : end;
  }

  void _delete(int from, int to) {
    _text.removeRange(from, to);
    _at = from;
  }

  static const _keys = {
    '\x1B[D': 'left', '\x1BOD': 'left', '\x02': 'left', //
    '\x1B[C': 'right', '\x1BOC': 'right', '\x06': 'right', //
    '\x1Bb': 'word left', '\x1B[1;3D': 'word left', '\x1Bf': 'word right',
    '\x1B[1;3C': 'word right', //
    '\x1B[H': 'start', '\x1BOH': 'start', '\x01': 'start', //
    '\x1B[F': 'end', '\x1BOF': 'end', '\x05': 'end', //
    '\x7F': 'back', '\b': 'back', '\x1B[3~': 'delete', '\x04': 'delete', //
    '\x1B\x7F': 'back word', '\x17': 'back word', '\x15': 'back line',
    '\x0B': 'cut', //
    '\x1B\r': 'new line', '\x1B\n': 'new line', '\x1B[13;2u': 'new line', //
    // A terminal can give Enter as either one.
    '\r': 'send', '\n': 'send', //
  };

  /// Handles the first key of [input], whose characters are bytes. Returns how
  /// many it took, and whether the key sends the message. 0 is a key that is
  /// not for the text, or one that is not complete yet.
  (int, bool) key(String input) {
    final key = _keys.keys.where(input.startsWith).firstOrNull;
    if (key != null) {
      switch (_keys[key]) {
        case 'left':
          _at = _before(_at);
        case 'right':
          _at = _after(_at);
        case 'word left':
          _at = _wordBefore();
        case 'word right':
          _at = _wordAfter();
        case 'start':
          _at = _lineStart;
        case 'end':
          _at = _lineEnd;
        case 'back':
          _delete(_before(_at), _at);
        case 'delete':
          _text.removeRange(_at, _after(_at));
        case 'back word':
          _delete(_wordBefore(), _at);
        case 'back line':
          _delete(_lineStart, _at);
        case 'cut':
          _text.removeRange(_at, _lineEnd);
        case 'new line':
          insert('\n');
        case 'send':
          return (1, text.trim().isNotEmpty);
      }
      return (key.length, false);
    }
    final first = input.codeUnitAt(0);
    if (first == 27) return (0, false);
    final size = first < 0xC0
        ? 1
        : first < 0xE0
            ? 2
            : first < 0xF0
                ? 3
                : 4;
    if (input.length < size) return (0, false);
    insert(utf8.decode(latin1.encode(input.substring(0, size)),
        allowMalformed: true));
    return (size, false);
  }

  static const _back = '\x1B[48;5;236m', _most = 6;

  /// An empty row in the color of the composer.
  static const space = '$_back\x1B[K$reset';

  /// The rows to draw. Of a long text, the ones around the cursor.
  List<String> rows(int columns) {
    const start = '$_back\x1B[1;38;5;79m❯ \x1B[22;39m';
    if (_text.isEmpty) {
      final shown = active ? activeHint : hint;
      final cut = fold(shown, max(1, columns - 4)).first;
      return [
        '$start${active ? '\x1B[7m \x1B[27m' : ''}$dim$cut$_back\x1B[K$reset'
      ];
    }
    final rows = <StringBuffer>[StringBuffer()];
    var used = 0, row = 0;
    for (var i = 0; i <= _text.length; i++) {
      final rune = i < _text.length ? _text[i] : 10;
      final wide = rune == 10 ? 1 : runeWidth(rune);
      if (used + wide > max(2, columns - 3)) {
        rows.add(StringBuffer());
        used = 0;
      }
      final shown = rune == 10 ? ' ' : String.fromCharCode(rune);
      if (i == _at) {
        row = rows.length - 1;
        rows.last.write(active ? '\x1B[7m$shown\x1B[27m' : shown);
      } else {
        rows.last.write(shown);
      }
      used += wide;
      if (rune == 10 && i < _text.length) {
        rows.add(StringBuffer());
        used = 0;
      }
    }
    final top = max(0, min(row - _most ~/ 2, rows.length - _most));
    return [
      for (final (i, line) in rows.indexed.skip(top).take(_most))
        '${i == 0 ? start : '$_back  '}$line\x1B[K$reset'
    ];
  }
}
