import 'package:agent_sidebar/claude.dart';
import 'package:agent_sidebar/item.dart';
import 'package:test/test.dart';

Json queued(Object prompt, String from, {bool? meta}) => {
      'type': 'attachment',
      'timestamp': '2026-12-30T15:00:02Z',
      'isSidechain': false,
      'attachment': {
        'type': 'queued_command',
        'prompt': prompt,
        'origin': {'kind': from},
        if (meta != null) 'isMeta': meta,
      }
    };

void main() {
  test('reads a message that the user sent while Claude worked', () {
    final item = Claude().messages(queued('Also add a test', 'human')).single;
    expect((item.kind, item.text, item.when),
        (Kind.you, 'Also add a test', '2026-12-30T15:00:02Z'));
  });

  test('reads an image that the user sent while Claude worked', () {
    final item = Claude()
        .messages(queued([
          {'type': 'text', 'text': 'Like this'},
          {
            'type': 'image',
            'source': {'type': 'base64', 'data': 'AAAA'}
          },
        ], 'human'))
        .single;
    expect(item.text, 'Like this');
    expect(item.images, ['AAAA']);
  });

  test('skips notices that nobody typed', () {
    expect(Claude().messages(queued('<task>', 'task-notification')), isEmpty);
    expect(Claude().messages(queued('Hello', 'peer', meta: true)), isEmpty);
  });
}
