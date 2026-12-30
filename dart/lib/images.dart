/// Pictures in the terminal, with the Kitty graphics protocol.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'config.dart';
import 'item.dart';
import 'render.dart';
import 'services.dart' show agentName;
import 'text.dart';

/// Whether the terminal shows pictures between the text.
bool get showsImages =>
    stdout.hasTerminal &&
    const {'rex', 'ghostty', 'kitty'}
        .contains(Platform.environment['TERM_PROGRAM']);

/// The commands that load a PNG. The text cells that [Renderer] prints show it.
String load(int id, Uint8List png, int columns, int rows) {
  final data = base64.encode(png), out = StringBuffer();
  for (var i = 0; i < data.length; i += 4096) {
    final more = i + 4096 < data.length ? 1 : 0;
    out.write('\x1B_G${i == 0 ? 'a=T,U=1,f=100,i=$id,c=$columns,r=$rows,' : ''}'
        'q=2,m=$more;${data.substring(i, min(i + 4096, data.length))}\x1B\\');
  }
  return out.toString();
}

const _iconFiles = {
  Kind.agent: 'agent.png', Kind.you: 'you.png', Kind.call: 'tool.png', //
  Kind.queued: 'you.png', //
};

/// The commands that load each icon that is there. The first folder in the
/// settings that has a file wins.
///
/// The `agent.png` of the user can be the logo of Claude. Codex has its own
/// `codex.png`, or the icon that comes with the plugin.
Map<Kind, String> loadIcons(Config config) {
  if (!showsImages) return const {};
  final icons = <Kind, String>{};
  for (final MapEntry(key: kind, value: name) in _iconFiles.entries) {
    final folders = config.icons.split(':');
    for (final path in [
      if (kind == Kind.agent && agentName == 'Codex') ...[
        for (final folder in folders) '$folder/codex.png',
        '${folders.last}/$name',
      ] else
        for (final folder in folders) '$folder/$name'
    ]) {
      final file = File(path);
      if (path.startsWith('/') && path.lastIndexOf('/') == 0 ||
          !file.existsSync()) {
        continue;
      }
      final bytes = file.readAsBytesSync();
      final quiet = kind == Kind.call ? bytes : queuedIcon(bytes) ?? bytes;
      icons[kind] =
          load(iconIds[kind]!, kind == Kind.queued ? quiet : bytes, 4, 2);
      if (kind == Kind.agent) {
        icons[kind] = '${icons[kind]}${load(waitingAgent, quiet, 4, 2)}';
      }
      break;
    }
  }
  return icons;
}

/// How much of a pixel is inside, from its distance to the edge.
double _cover(double distance) => (0.5 - distance).clamp(0.0, 1.0);

/// The picture of the user in gray with a clock on it, or null.
Uint8List? queuedIcon(Uint8List bytes) {
  final img.Image picture;
  try {
    var read = img.decodeImage(bytes);
    if (read == null) return null;
    if (min(read.width, read.height) > 256) {
      read = img.copyResize(read, width: 144);
    }
    picture = read.convert(format: img.Format.uint8, numChannels: 4);
  } catch (_) {
    return null;
  }
  const back = [13, 17, 23], ring = [236, 180, 70];
  final r = min(picture.width, picture.height) * 0.29, line = r * 0.11;
  for (final pixel in picture) {
    final x = pixel.x + 0.5 - (picture.width - r),
        y = pixel.y + 0.5 - (picture.height - r);
    final d = sqrt(x * x + y * y);
    final up = sqrt(x * x + pow(y - y.clamp(-r * 0.46, 0), 2));
    final side = sqrt(pow(x - x.clamp(0, r * 0.36), 2) + y * y);
    final disc = _cover(d - r);
    final ink =
        max(_cover((d - r * 0.8).abs() - line), _cover(min(up, side) - line));
    final gray = 0.3 * pixel.r + 0.59 * pixel.g + 0.11 * pixel.b;
    int mix(num c, int i) {
      var v = (0.8 * gray + 0.2 * c) * 0.6;
      v += (back[i] - v) * disc;
      return (v + (ring[i] - v) * ink).round();
    }

    pixel.setRgba(mix(pixel.r, 0), mix(pixel.g, 1), mix(pixel.b, 2),
        (pixel.a + (255 - pixel.a) * disc).round());
  }
  return img.encodePng(picture);
}

/// Accents that number the rows of a picture, from the Kitty protocol.
const _marks = [
  0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, //
  0x0346, 0x034A, 0x034B, 0x034C, 0x0350, 0x0351, 0x0352, 0x0357, //
  0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369, //
  0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, //
  0x0485, 0x0486, 0x0487, 0x0592, 0x0593, 0x0594, 0x0595, 0x0597, //
  0x0598, 0x0599, 0x059C, 0x059D, 0x059E, 0x059F, 0x05A0, 0x05A1, //
  0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610, 0x0611, //
  0x0612, 0x0613, 0x0614, 0x0615, 0x0616, 0x0617, 0x0657, 0x0658, //
  0x0659, 0x065A, 0x065B, 0x065D, 0x065E, 0x06D6, 0x06D7, 0x06D8, //
  0x06D9, 0x06DA, 0x06DB, 0x06DC, 0x06DF, 0x06E0, 0x06E1, 0x06E2, //
  0x06E4, 0x06E7, 0x06E8, 0x06EB, 0x06EC, 0x0730, 0x0732, 0x0733, //
  0x0735, 0x0736, 0x073A, 0x073D, 0x073F, 0x0740, 0x0741, 0x0743, //
  0x0745, 0x0747, 0x0749, 0x074A, 0x07EB, 0x07EC, 0x07ED, 0x07EE, //
  0x07EF, 0x07F0, 0x07F1, 0x07F3, 0x0816, 0x0817, 0x0818, 0x0819, //
  0x081B, 0x081C, 0x081D, 0x081E, 0x081F, 0x0820, 0x0821, 0x0822, //
];

class Picture {
  Picture._(this.png, this.width, this.height);

  final Uint8List png;
  final int width, height;

  /// Reads a picture in any usual format, or gives null.
  static Picture? read(String data) {
    try {
      final bytes = base64.decode(data);
      var image = img.decodeImage(bytes);
      if (image == null) return null;
      final isPng = bytes.length > 4 && bytes[0] == 0x89 && bytes[1] == 0x50;
      final large = max(image.width, image.height) > 3000;
      if (large) {
        image = image.width > image.height
            ? img.copyResize(image, width: 3000)
            : img.copyResize(image, height: 3000);
      }
      return Picture._(isPng && !large ? bytes : img.encodePng(image, level: 1),
          image.width, image.height);
    } catch (_) {
      return null;
    }
  }

  /// The load commands, and the rows of text that show the picture in a pane
  /// of [columns] by [lines]. A cell is about twice as high as wide.
  (String, List<String>) place(int id, int columns, int lines) {
    const cellWidth = 9, cellHeight = 18;
    final scale = [
      1.0,
      (columns - 4) * cellWidth / width,
      (lines - 5) * cellHeight / height
    ].reduce(min);
    final c = max(1, (width * scale / cellWidth).round());
    final r = (height * scale / cellHeight).round().clamp(1, _marks.length);
    String mark(int i) => String.fromCharCode(_marks[i]);
    return (
      load(id, png, c, r),
      // The first cell says the row, and the others count the columns.
      [
        for (var y = 0; y < r; y++)
          '  \x1B[38;5;${id}m\u{10EEEE}${mark(y)}${mark(0)}'
              '${'\u{10EEEE}' * (c - 1)}$reset'
      ]
    );
  }
}
