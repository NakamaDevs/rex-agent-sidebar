import 'package:agent_sidebar/editor.dart';
import 'package:agent_sidebar/item.dart';
import 'package:test/test.dart';

void main() {
  Item call(String name, Object args) =>
      Item(Kind.call, '', name: name, args: args);

  test('names each file so that the editor knows its language', () {
    expect(
        editorFiles([
          call('Bash', {'command': 'ls', 'description': 'List'})
        ]),
        [('command.sh', '# List\nls')]);
    expect(
        editorFiles([
          call('Write', {'file_path': '/a/b.py', 'content': 'x = 1'})
        ]),
        [('b.py', 'x = 1')]);
    expect(
        editorFiles([
          call('Edit',
              {'file_path': '/a.py', 'old_string': 'a', 'new_string': 'b'})
        ]),
        [('change.diff', '--- /a.py\n+++ /a.py\n@@ @@\n-a\n+b')]);
    expect(
        editorFiles([
          call('Find', {'q': 1})
        ]),
        [('input.json', '{\n  "q": 1\n}')]);
    expect(
        editorFiles([
          Item(Kind.result, '     1\tx = 1\n     2\ty = 2',
              name: 'Read', args: {'file_path': '/a/b.py'})
        ]),
        [('b.py', 'x = 1\ny = 2')]);
  });

  test('opens nvim to read, and other editors as they are', () {
    expect(
        editorCommand('nvim', ['a']), containsAllInOrder(['nvim', '-R', 'a']));
    expect(editorCommand('nvim', ['a'], view: '/v.lua'),
        containsAllInOrder(['-c', 'lua dofile([[/v.lua]])', 'a']));
    expect(editorCommand('code --wait', ['a']), ['code', '--wait', 'a']);
  });
}
