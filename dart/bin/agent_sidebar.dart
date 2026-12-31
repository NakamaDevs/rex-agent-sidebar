import 'dart:convert';
import 'dart:io';

import 'package:agent_sidebar/app.dart';
import 'package:agent_sidebar/config.dart';

const version = '0.6.1';
const usage = '''
agent-sidebar $version (Dart)

  agent-sidebar sidebar BLOCK messages|tools [--config JSON]
  agent-sidebar popup FILE [--config JSON]
  agent-sidebar print TRANSCRIPT messages|all|tools
  agent-sidebar --version

The rex-agent-sidebar plugin starts this program. See the README.''';

Future<void> main(List<String> arguments) async {
  final args = [...arguments];
  final at = args.indexOf('--config');
  final config = Config(at < 0 || at + 1 >= args.length
      ? {}
      : jsonDecode(args[at + 1]) as Map<String, dynamic>);
  if (at >= 0) {
    args.removeRange(at, args.length < at + 2 ? args.length : at + 2);
  }
  switch (args) {
    case ['sidebar', final block, final view]:
      await runSidebar(block, config, onlyTools: view == 'tools');
    case ['popup', final file]:
      await runPopup(file, config);
    case ['print', final file, final view]:
      printTranscript(File(file), config,
          tools: view == 'all', only: view == 'tools');
      await stdout.flush();
      exit(0);
    case ['--version']:
      stdout.writeln('agent-sidebar $version');
      exit(0);
    default:
      stderr.writeln(usage);
      exit(64);
  }
  // Close the pane, also where Rex would keep it open.
  final own = Platform.environment['REX_BLOCK'];
  if (own != null) await Process.run('rex', ['block', 'close', own]);
  exit(0);
}
