import 'package:agent_sidebar/config.dart';
import 'package:test/test.dart';

void main() {
  test('finds its own files without paths from the plugin', () {
    final config = Config({}, root: '/host/plugin');
    expect(config.helper, '/host/plugin/bin/translate');
    expect(config.view, '/host/plugin/nvim/view.lua');
    expect(config.icons, '/host/plugin/icons');
  });

  test('puts the icons of the user before its own', () {
    final config =
        Config({'icons': '~/mine'}, root: '/host/plugin', home: '/Users/me');
    expect(config.icons, '/Users/me/mine:/host/plugin/icons');
  });

  test('keeps the paths that a plugin up to 0.6 sends', () {
    final config = Config({
      'helper': '/old/bin/translate',
      'view': '/old/nvim/view.lua',
      'icons': '/old/icons'
    }, root: '/host/plugin');
    expect(config.helper, '/old/bin/translate');
    expect(config.view, '/old/nvim/view.lua');
    expect(config.icons, '/old/icons:/host/plugin/icons');
  });
}
