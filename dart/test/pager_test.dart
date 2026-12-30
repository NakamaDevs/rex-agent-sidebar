import 'package:agent_sidebar/item.dart';
import 'package:agent_sidebar/pager.dart';
import 'package:test/test.dart';

String click(int row, {int button = 0, int column = 5}) =>
    '\x1B[<$button;$column;${row}M\x1B[<$button;$column;${row}m';

void main() {
  late Pager pager;
  late List<Event> events;
  final one = Item(Kind.agent, 'one'), two = Item(Kind.agent, 'two');

  setUp(() {
    pager = Pager(copy: (_) async => true)
      ..rows = [('one', one), ('two', two), ('', null)];
    events = [];
    pager.events.listen(events.add);
  });

  Future<List<Item>> opened(List<String> input, {int pause = 0}) async {
    for (final s in input) {
      pager.feed(s);
      await Future<void>.delayed(Duration(milliseconds: pause));
    }
    return [
      for (final e in events)
        if (e is Open) e.item
    ];
  }

  test('one click opens nothing',
      () async => expect(await opened([click(1)]), isEmpty));
  test('a double click opens the item',
      () async => expect(await opened([click(1), click(1)]), [one]));
  test('a triple click opens it once',
      () async => expect(await opened([click(1), click(1), click(1)]), [one]));
  test(
      'two slow clicks open nothing',
      () async =>
          expect(await opened([click(1), click(1)], pause: 600), isEmpty));
  test('clicks on two items open nothing',
      () async => expect(await opened([click(1), click(2)]), isEmpty));
  test('only q three times in a row closes', () async {
    await opened(['q', 'q', 'j', 'q', 'q']);
    expect(events, isEmpty);
    await opened(['q']);
    expect(events, [isA<Quit>()]);
  });
  test('a click with Option opens the item',
      () async => expect(await opened([click(2, button: 8)]), [two]));
}
