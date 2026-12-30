/// One thing to show: a message, a tool call, or its output.
library;

/// A [queued] message is one of the user that the agent has not read yet.
enum Kind { agent, you, queued, approval, note, call, result }

class Item {
  Item(this.kind, this.text,
      {this.id,
      this.when,
      this.images = const [],
      this.striped = false,
      this.name = '',
      this.args,
      this.label = '',
      this.failed = false,
      this.answer = ''});

  final Kind kind;

  /// Of a call or its output: the ID of the call.
  final Object? id;

  /// The message, or the output of a tool. Of an approval: its title, and
  /// below it the explanation, which comes later.
  String text;

  /// Of an approval: what the user answered, once it is known.
  String answer;

  /// Of an approval: when it was answered.
  String? when;

  /// Images as base64.
  final List<String> images;
  final bool striped;

  /// Of a call and its output. They share the [args] object.
  final String name, label;
  final Object? args;
  final bool failed;

  bool get isTool => kind == Kind.call || kind == Kind.result;

  Item copy({String? text, Kind? kind, List<String>? images, bool? striped}) =>
      Item(kind ?? this.kind, text ?? this.text,
          when: when,
          images: images ?? this.images,
          striped: striped ?? this.striped,
          name: name,
          args: args,
          label: label,
          failed: failed,
          answer: answer);

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'text': text,
        'when': when,
        'images': images,
        'name': name,
        'args': args,
        'label': label,
        'failed': failed,
        'answer': answer,
      };

  /// Reads what [toJson] wrote. An older sidebar can still be open after an
  /// update, so nothing but the kind has to be there.
  static Item fromJson(Map<String, dynamic> j) => Item(
      Kind.values.asNameMap()[j['kind']] ?? Kind.agent, '${j['text'] ?? ''}',
      when: j['when'] as String?,
      images: (j['images'] as List? ?? []).cast<String>(),
      name: '${j['name'] ?? ''}',
      args: j['args'],
      label: '${j['label'] ?? ''}',
      failed: j['failed'] == true,
      answer: '${j['answer'] ?? ''}');
}
