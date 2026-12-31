/// A small full-screen pager for the sidebar and the pop-up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'composer.dart';
import 'item.dart';
import 'selection.dart';
import 'text.dart';

sealed class Event {}

class Quit extends Event {
  Quit({required this.escape});

  /// Whether the key was Esc, not q three times.
  final bool escape;
}

/// A double click, or a click with Option held down, on an item.
class Open extends Event {
  Open(this.item);
  final Item item;
}

class Press extends Event {
  Press(this.button);
  final String button;
}

/// The user sends the text of the composer.
class Send extends Event {
  Send(this.text);
  final String text;
}

typedef Row = (String text, Item? item);

/// A button of the bottom row. It has a color of its own while it is on.
class Button {
  const Button(this.name, this.text, {this.on = false, this.color});

  final String name, text;
  final bool on;

  /// Its style, if it is not one of the usual two.
  final String? color;

  static const off = '\x1B[38;5;252;48;5;238m';
  static const green = '\x1B[1;38;5;16;48;5;79m',
      red = '\x1B[1;38;5;231;48;5;131m';
  String get style => color ?? (on ? green : off);

  @override
  String toString() => '$name$text$on';
}

/// Rows with scrolling. It stays at the end while the user has not scrolled
/// up. Text that the user selects with the mouse is copied.
class Pager {
  Pager({String Function(String)? say, this.copy = copyText})
      : say = say ?? ((text) => text);

  /// Gives a word of the interface in the current language.
  final String Function(String) say;
  final Future<bool> Function(String) copy;
  List<Row> rows = [];
  int top = 0;
  bool follow = true;
  String note = '';

  /// Shown at the left of the bottom row when there is no note. A click on it
  /// is a [Press] of "help".
  String hint = '';

  /// The buttons at the right of the bottom row.
  List<Button> buttons = [];

  /// Where the user writes a message. Null for no such line.
  Composer? composer;

  /// The buttons for a request, above the composer. The first ones are at the
  /// left with [question] after them, and [last] is at the right.
  List<Button> actions = [];
  String question = '';
  Button? last;

  /// Says for a moment what went wrong, in the row of the actions.
  String remark = '';
  Timer? _remarkEnd;

  /// Name and text of the rows of the open menu, above the buttons. A click
  /// on a row is a [Press], and any click closes it.
  List<(String, String)> menu = [];

  final _events = StreamController<Event>();
  final _resized = StreamController<void>();
  final _done = <StreamSubscription<void>>[];
  String _buffer = '';
  int? _pressed;
  Timer? _escape;

  /// The two ends of the selection, and the rows it had.
  Place? _anchor, _head;
  List<String> _chosen = const [];
  bool _dragging = false, _followed = true;

  /// Moves the rows while the mouse is at the top or the bottom.
  Timer? _edge;

  /// Says for a moment how much was copied.
  String notice = '';
  Timer? _noticeEnd;

  Stream<Event> get events => _events.stream;
  Stream<void> get resized => _resized.stream;

  int get columns => stdout.hasTerminal ? stdout.terminalColumns : 80;
  int get lines => stdout.hasTerminal ? stdout.terminalLines : 24;
  int get height =>
      max(1, lines - _foot.length - (note.isEmpty && buttons.isEmpty ? 0 : 1));

  bool get _hasActions => remark.isNotEmpty || actions.isNotEmpty;

  /// Whether there is room for an empty row above and below the composer.
  bool get _roomy => lines >= 16;

  /// The rows between the text and the bottom row.
  List<String> get _foot => [
        if (_hasActions) ...[_actionRow(), if (_roomy) ''],
        if (composer case final composer?) ...[
          if (_roomy) Composer.space,
          ...composer.rows(columns),
          // Then one without color, so that it does not touch the buttons.
          if (_roomy) ...[Composer.space, ''],
        ],
      ];

  /// First column, last column and button of each action.
  List<(int, int, Button)> _actionPlaces() {
    if (remark.isNotEmpty) return const [];
    var x = 1;
    return [
      for (final b in actions) (x, (x += width(b.text) + 1) - 2, b),
      if (last case final b?) (max(x, columns - width(b.text)), columns - 1, b),
    ];
  }

  String _actionRow() {
    if (remark.isNotEmpty) {
      return '\x1B[1;31m${fold(remark, max(1, columns - 1)).first}$reset';
    }
    final places = _actionPlaces(), out = StringBuffer();
    final start = places[actions.length - 1].$2 + 2;
    final room = (last == null ? columns : places.last.$1) - start - 1;
    if (question.isNotEmpty && room > 3) {
      out.write('\x1B[${start}G$bold${fold(question, room).first}$reset');
    }
    for (final (first, _, button) in places) {
      out.write('\x1B[${first}G${button.style}${button.text}$reset');
    }
    return '$out';
  }

  void open() {
    stdin
      ..echoMode = false
      ..lineMode = false;
    _done
      ..add(stdin.listen((bytes) => feed(latin1.decode(bytes)),
          onDone: () => _events.add(Quit(escape: false))))
      ..add(ProcessSignal.sigwinch.watch().listen((_) => _resized.add(null)));
    for (final signal in [
      ProcessSignal.sighup,
      ProcessSignal.sigterm,
      ProcessSignal.sigint
    ]) {
      _done.add(signal.watch().listen((signal) {
        // Control-C while the user writes only empties the text.
        if (signal == ProcessSignal.sigint && (composer?.active ?? false)) {
          composer!
            ..clear()
            ..active = false;
          return draw();
        }
        _events.add(Quit(escape: false));
      }));
    }
    stdout.write('\x1B[?1049h\x1B[?25l\x1B[?7l'
        '\x1B[?1002h\x1B[?1006h\x1B[?2004h');
  }

  Future<void> close() async {
    _edge?.cancel();
    _noticeEnd?.cancel();
    _remarkEnd?.cancel();
    try {
      stdout.write(
          '\x1B[?2004l\x1B[?1002l\x1B[?1006l\x1B[?7h\x1B[?25h\x1B[?1049l');
      await stdout.flush();
      stdin
        ..lineMode = true
        ..echoMode = true;
    } catch (_) {
      // The pane is already closed.
    }
    for (final s in _done) {
      unawaited(s.cancel());
    }
  }

  int _clamp() {
    final end = max(0, rows.length - height);
    if (follow) top = end;
    top = top.clamp(0, end);
    return end;
  }

  void draw() {
    final end = _clamp(),
        out = StringBuffer('\x1B[?2026h'),
        height = this.height;
    if (_head != null && _between().join('\n') != _chosen.join('\n')) {
      _unselect(); // there are other rows now
    }
    for (var y = 0; y < height; y++) {
      final i = top + y;
      out.write('\x1B[${y + 1};1H$reset\x1B[K');
      if (i < rows.length) out.write(_row(i));
    }
    for (final (i, row) in _foot.indexed) {
      out.write('\x1B[${height + i + 1};1H$reset\x1B[K$row');
    }
    if (note.isNotEmpty || buttons.isNotEmpty) {
      final places = _places();
      var text = note.isEmpty
          ? hint
          : follow || end == 0
              ? note
              : '$note  (End: ↓)';
      final room = max(
          0,
          (notice.isNotEmpty
                  ? _noticePlace
                  : places.isEmpty
                      ? columns
                      : places.first.$1) -
              2);
      if (width(text) > room) text = room == 0 ? '' : fold(text, room).first;
      out.write(
          '\x1B[$lines;1H$reset\x1B[K${note.isEmpty ? dim : '\x1B[1;33m'}$text$reset');
      for (final (i, (first, _, _)) in places.indexed) {
        out.write(
            '\x1B[$lines;${first}H${buttons[i].style}${buttons[i].text}$reset');
      }
    }
    if (menu.isNotEmpty) {
      final (first, wide) = _menuPlace;
      for (final (i, (_, text)) in menu.indexed) {
        final y = height - menu.length + i + 1;
        if (y < 1) continue;
        out.write(
            '\x1B[$y;${first}H${Button.off}$text${' ' * (wide - width(text))}$reset');
      }
    }
    if (notice.isNotEmpty) {
      out.write('\x1B[$lines;${_noticePlace}H\x1B[1;32m$notice$reset');
    }
    stdout.write(out..write('\x1B[?2026l'));
  }

  /// The first column and the width of the menu, at the right.
  (int, int) get _menuPlace {
    final wide = menu.fold(0, (n, row) => max(n, width(row.$2)));
    return (max(1, columns - wide), wide);
  }

  /// The column of the notice: the center, or left of the buttons.
  int get _noticePlace {
    final places = _places(), n = width(notice);
    return max(
        1,
        min((columns - n) ~/ 2 + 1,
            (places.isEmpty ? columns : places.first.$1) - n - 1));
  }

  (Place, Place) get _ends {
    final (a, b) = (_anchor!, _head!);
    return a.$1 < b.$1 || a.$1 == b.$1 && a.$2 <= b.$2 ? (a, b) : (b, a);
  }

  List<String> _between() {
    final (first, last) = _ends;
    return [
      for (var i = first.$1; i <= last.$1 && i < rows.length; i++) rows[i].$1
    ];
  }

  String _row(int i) {
    if (_head == null) return rows[i].$1;
    final (first, last) = _ends;
    if (i < first.$1 || i > last.$1) return rows[i].$1;
    return marked(rows[i].$1, i == first.$1 ? first.$2 : 0,
        i == last.$1 ? last.$2 : 1 << 30);
  }

  void _unselect() {
    _edge?.cancel();
    _edge = null;
    _anchor = _head = null;
    _dragging = false;
  }

  /// Selects up to a cell. At the top or the bottom the rows move.
  bool _drag(int column, int y) {
    final anchor = _anchor;
    if (anchor == null || rows.isEmpty) return false;
    final place = (min(top + y.clamp(0, height - 1), rows.length - 1), column);
    if (!_dragging) {
      if (place == anchor) return false;
      _dragging = true;
      _followed = follow;
      follow = false;
    }
    _edge?.cancel();
    _edge = y > 0 && y < height
        ? null
        : Timer(const Duration(milliseconds: 50), () {
            scroll(y <= 0 ? -1 : 1);
            _drag(column, y);
            draw();
          });
    _head = place;
    _chosen = _between();
    return true;
  }

  /// The end of a selection: copies it.
  void _drop() {
    _edge?.cancel();
    _edge = null;
    _dragging = false;
    follow = _followed;
    _clicked = null;
    final (first, last) = _ends;
    final text = selectedText(_chosen, first.$2, last.$2, columns);
    if (text.trim().isEmpty) return;
    unawaited(copy(text).then((worked) {
      if (!worked) return;
      final n = text.runes.length;
      tell(n == 1
          ? say('✓ 1 character copied')
          : say('✓ %d characters copied').replaceFirst('%d', '$n'));
    }));
  }

  /// Shows a notice for a moment.
  void tell(String text) {
    notice = text;
    draw();
    _noticeEnd?.cancel();
    _noticeEnd = Timer(const Duration(seconds: 3), () {
      notice = '';
      draw();
    });
  }

  /// Shows what went wrong for a moment.
  void warn(String text) {
    remark = text;
    draw();
    _remarkEnd?.cancel();
    _remarkEnd = Timer(const Duration(seconds: 6), () {
      remark = '';
      draw();
    });
  }

  /// First column, last column and name of each button.
  List<(int, int, String)> _places() {
    var x = columns - buttons.fold<int>(0, (n, b) => n + width(b.text) + 1);
    return [
      for (final Button(:name, :text) in buttons)
        (max(1, x), (x += width(text) + 1) - 2, name)
    ];
  }

  void scroll(int by) {
    follow = false;
    top += by;
    follow = top >= _clamp();
    if (_dragging) {
      _followed = follow;
      follow = false;
    }
  }

  static const _keys = {
    '\x1B[A': 'up', '\x1BOA': 'up', 'k': 'up', '\x1B[B': 'down', //
    '\x1BOB': 'down', 'j': 'down', '\x1B[5~': 'pgup', 'b': 'pgup', //
    '\x1B[6~': 'pgdn', ' ': 'pgdn', '\x1B[H': 'home', '\x1BOH': 'home', //
    'g': 'home', '\x1B[F': 'end', '\x1BOF': 'end', 'G': 'end', 'q': 'quit', //
  };
  static final _mouse = RegExp('^\x1B\\[<(\\d+);(\\d+);(\\d+)([Mm])');
  static final _other = RegExp('^(?:\x1B\\[[0-9;<?]*[@-~]|\x1BO.|\x1B[^\\[O])');

  static const _paste = '\x1B[200~', _pasted = '\x1B[201~';
  int _quits = 0;
  final _sinceQuit = Stopwatch()..start();

  /// Handles input from the terminal.
  void feed(String input) {
    _escape?.cancel();
    _buffer += input;
    var moved = false;
    while (_buffer.isNotEmpty) {
      if (_mouse.firstMatch(_buffer) case final m?) {
        _buffer = _buffer.substring(m.end);
        moved |= _onMouse(int.parse(m[1]!), int.parse(m[2]!),
            int.parse(m[3]!) - 1, m[4] == 'M');
        continue;
      }
      if (_buffer.startsWith(_paste)) {
        final end = _buffer.indexOf(_pasted);
        if (end < 0) break; // not complete yet
        composer
          ?..insert(utf8.decode(
              latin1.encode(_buffer.substring(_paste.length, end)),
              allowMalformed: true))
          ..active = true;
        _buffer = _buffer.substring(end + _pasted.length);
        moved = true;
        continue;
      }
      if (composer case final composer? when composer.active) {
        final (taken, send) = composer.key(_buffer);
        if (taken > 0) {
          _buffer = _buffer.substring(taken);
          if (send) _events.add(Send(composer.text));
          moved = true;
          continue;
        }
        if (!_buffer.startsWith('\x1B')) break; // half of a character
      } else if (composer != null && 'i\r\n'.contains(_buffer[0])) {
        _buffer = _buffer.substring(1);
        composer!.active = true;
        moved = true;
        continue;
      }
      final key = _keys.keys.where((k) => _buffer.startsWith(k)).firstOrNull;
      if (key != null) {
        _buffer = _buffer.substring(key.length);
        final page = max(1, height - 2);
        switch (_keys[key]) {
          case 'quit':
            // One q alone is easy to press by accident.
            _quits = _sinceQuit.elapsed < const Duration(seconds: 1)
                ? _quits + 1
                : 1;
            _sinceQuit.reset();
            if (_quits == 3) _events.add(Quit(escape: false));
            continue;
          case 'up':
            scroll(-1);
          case 'down':
            scroll(1);
          case 'pgup':
            scroll(-page);
          case 'pgdn':
            scroll(page);
          case 'home':
            scroll(-rows.length);
          case 'end':
            scroll(rows.length);
        }
        moved = true;
        _quits = 0;
      } else if (_buffer.startsWith('\x1B')) {
        final m = _other.firstMatch(_buffer);
        if (m == null) {
          if (_buffer.length > 32) _buffer = '';
          break; // not complete yet
        }
        _buffer = _buffer.substring(m.end);
      } else {
        _buffer = _buffer.substring(1);
      }
    }
    // A lone Esc is a key. Esc with more behind it starts a sequence.
    if (_buffer == '\x1B') {
      _escape = Timer(const Duration(milliseconds: 150), () {
        _buffer = '';
        if (composer?.active ?? false) {
          composer!.active = false;
          return draw();
        }
        if (menu.isNotEmpty) {
          menu = [];
          return draw();
        }
        _events.add(Quit(escape: true));
      });
    }
    if (moved) draw();
  }

  /// The item of the last click, and when it was. A second click on it soon
  /// after opens it.
  Item? _clicked;
  final _sinceClick = Stopwatch();
  static const _doubleClick = Duration(milliseconds: 500);

  void _onItem(Item? item, {required bool option}) {
    final again = item != null &&
        identical(item, _clicked) &&
        _sinceClick.elapsed < _doubleClick;
    _clicked = option || again ? null : item;
    _sinceClick
      ..reset()
      ..start();
    if (item != null && (option || again)) _events.add(Open(item));
  }

  /// Returns whether the view moved.
  bool _onMouse(int button, int x, int y, bool down) {
    if (button == 64 || button == 65) {
      scroll(button == 64 ? -3 : 3);
      return true;
    }
    if (menu.isNotEmpty) {
      if (button != 0 || down) return false;
      final i = y - height + menu.length;
      final (first, wide) = _menuPlace;
      if (y < height && i >= 0 && x >= first && x < first + wide) {
        _events.add(Press(menu[i].$1));
      }
      menu = [];
      return true;
    }
    if (button == 32 || button == 40) return down && _drag(x - 1, y);
    final option = button == 8;
    if (button != 0 && !option) return false;
    if (down) {
      final had = _head != null || (composer?.active ?? false) && y < height;
      if (y < height) composer?.active = false;
      _unselect();
      _pressed = y;
      if (y < height && top + y < rows.length) _anchor = (top + y, x - 1);
      return had;
    }
    if (_dragging) {
      _drop();
      _pressed = null;
      return true;
    }
    if (_pressed == y) {
      if (y < height) {
        final i = top + y;
        _onItem(i < rows.length ? rows[i].$2 : null, option: option);
      } else if (y == height && _hasActions) {
        for (final (first, last, button) in _actionPlaces()) {
          if (x >= first && x <= last) _events.add(Press(button.name));
        }
      } else if (y < height + _foot.length) {
        composer?.active = true;
        _pressed = null;
        return true;
      } else {
        if (note.isEmpty && x <= width(hint)) _events.add(Press('help'));
        for (final (first, last, name) in _places()) {
          if (x >= first && x <= last) _events.add(Press(name));
        }
      }
    }
    _pressed = null;
    return false;
  }
}
