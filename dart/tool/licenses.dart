/// Copies the licenses of the packages in the compiled program to a folder.
///
///   dart run tool/licenses.dart FOLDER
library;

import 'dart:convert';
import 'dart:io';

const used = {
  ...['highlight', 'image', 'archive', 'xml', 'petitparser', 'collection'],
  ...['meta', 'path', 'typed_data', 'crypto', 'posix', 'ffi'],
};

void main(List<String> args) {
  final config = File('.dart_tool/package_config.json').absolute;
  final packages =
      (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List;
  for (final p in packages.cast<Map<String, dynamic>>()) {
    if (!used.contains(p['name'])) continue;
    final folder = config.uri.resolve('${p['rootUri']}/');
    File.fromUri(folder.resolve('LICENSE'))
        .copySync('${args.single}/${p['name']}.txt');
  }
}
