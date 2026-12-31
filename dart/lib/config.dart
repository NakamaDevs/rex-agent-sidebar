/// Settings from the plugin's setup{} and the words of the interface.
library;

import 'dart:convert';
import 'dart:io';

class Config {
  Config(Map<String, dynamic> json, {String? root, String? home})
      : explain = json['explain'] == true,
        language = (json['language'] as String? ?? '').toLowerCase(),
        choices = {
          if (json['language'] case final String first
              when first.isNotEmpty && json['languages'] != false)
            first.toLowerCase(),
          for (final code in json['languages'] is List
              ? json['languages'] as List
              : json['languages'] == null
                  ? languages.keys
                  : const [])
            '$code'.toLowerCase(),
        }.toList(),
        translator = json['translator'] as String? ??
            (Platform.isMacOS ? 'apple' : 'claude'),
        model = json['model'] as String? ?? 'haiku',
        helper = _or(json['helper'], '${root ?? _root}/bin/translate'),
        view = _or(json['view'], '${root ?? _root}/nvim/view.lua'),
        editor = json['editor'] as String? ?? '',
        write = json['write'] != false,
        key = json['key'] as String? ?? 'q',
        help = (json['help'] as Map? ?? {}).cast<String, String>(),
        icons = [
          for (final folder in (json['icons'] as String? ?? '').split(':'))
            if (folder.startsWith('~'))
              '${home ?? Config.home}${folder.substring(1)}'
            else if (folder.isNotEmpty)
              folder,
          '${root ?? _root}/icons'
        ].join(':'),
        data = json['data'] as String? ?? _defaultData(),
        source = jsonEncode(json);

  /// Whether to explain what the agent asks to run.
  final bool explain;

  /// The first language in the list of the translate button, or empty.
  final String language;

  /// The languages in the list of the translate button. Empty for no button.
  final List<String> choices;

  /// "apple" translates on this Mac. "claude" sends the text to Claude.
  final String translator;
  final String model;

  /// The program that translates on this Mac.
  final String helper;

  /// The script that arranges a tool call in Nvim.
  final String view;

  /// The editor that opens a tool call, such as "nvim". Empty for the pop-up
  /// of the sidebar.
  final String editor;

  /// Whether the user can write to the agent and answer its requests here.
  final bool write;

  /// The shortcut of this sidebar, for the bottom row.
  final String key;

  /// The shortcuts and settings in Markdown, by language.
  final Map<String, String> help;

  /// Folders with icon files, in order, separated by ":".
  final String icons;

  /// The private folder for translations.
  final String data;

  /// The settings as JSON, to start a pop-up with the same ones.
  final String source;

  static String get home => Platform.environment['HOME'] ?? '.';

  static String _or(Object? given, String own) =>
      given is String && given.isNotEmpty ? given : own;

  /// The folder of the plugin on this machine, which has bin/, icons/ and
  /// nvim/. The plugin can run on another machine, so it does not send it.
  static String get _root {
    final program = Platform.resolvedExecutable;
    final compiled = !program.split('/').last.startsWith('dart');
    // bin/agent-sidebar, or dart/bin/agent_sidebar.dart
    final bin = File(compiled ? program : Platform.script.toFilePath()).parent;
    return (compiled ? bin.parent : bin.parent.parent).path;
  }

  static String _defaultData() =>
      '${Platform.environment['XDG_DATA_HOME'] ?? '$home/.local/share'}/rex-agent-sidebar';
}

/// Languages of the translate button: name in English, and in the language.
const languages = {
  'en': ('English', 'English'),
  'es': ('Latin American Spanish', 'Español'),
  'pt': ('Brazilian Portuguese', 'Português'),
  'fr': ('French', 'Français'),
  'de': ('German', 'Deutsch'),
  'it': ('Italian', 'Italiano'),
  'ja': ('Japanese', '日本語'),
  'ko': ('Korean', '한국어'),
  'zh': ('Simplified Chinese', '中文'),
};

/// Words of the interface. A language that is not here keeps English ones.
const labels = {
  'es': {
    'Claude asks to: ': 'Claude pide permiso para: ',
    '● Claude is waiting for you. Answer in its pane.':
        '● Claude te espera. Responde en su panel.',
    '● Claude is waiting for you. Explaining the request…':
        '● Claude te espera. Explicando la solicitud…',
    ' show/hide · customize': ' mostrar/ocultar · personalizar',
    '✓ Approved': '✓ Aprobado',
    'queued': 'en cola',
    '● Claude is waiting for you.': '● Claude te espera.',
    ' ✓ Approve ': ' ✓ Aprobar ',
    ' ✗ Reject ': ' ✗ Rechazar ',
    ' Cancel ': ' Cancelar ',
    'Approve this once?': '¿Aprobar solo esta vez?',
    ' Yes, approve ': ' Sí, aprobar ',
    'Message Claude…': 'Mensaje para Claude…',
    'Enter sends · ⌥ Enter new line · Esc leaves':
        'Enter envía · ⌥ Enter otra línea · Esc sale',
    '✓ Sent': '✓ Enviado',
    '✗ Claude is not running in its pane.':
        '✗ Claude no está abierto en su panel.',
    '✗ Another program is open in the pane of Claude.':
        '✗ Hay otro programa abierto en el panel de Claude.',
    '✗ Claude waits for an answer first.':
        '✗ Claude espera primero una respuesta.',
    '✗ There is a draft in the pane of Claude. Send it or delete it first.':
        '✗ Hay un borrador en el panel de Claude. Envíalo o bórralo primero.',
    '✗ The pane of Claude does not show its input now.':
        '✗ El panel de Claude no muestra ahora dónde escribir.',
    '✗ The request is no longer the same. Look at it again.':
        '✗ La solicitud ya no es la misma. Revísala otra vez.',
    '✗ Rex could not send it.': '✗ Rex no pudo enviarlo.',
    'failed': 'falló',
    'translating…': 'traduciendo…',
    '✗ Denied': '✗ Rechazado',
    'Translating…': 'Traduciendo…',
    '✓ 1 character copied': '✓ 1 carácter copiado',
    '✓ %d characters copied': '✓ %d caracteres copiados',
    '1 image': '1 imagen',
    '%d images': '%d imágenes',
    '▣ %s, double-click to view': '▣ %s, haz doble clic para ver',
    ' Tools ': ' Herramientas ',
    'Original': 'Original',
    '  Esc to close': '  Esc para cerrar',
    'Nothing to show for this pane yet.': 'Todavía no hay nada que mostrar.',
  },
};
