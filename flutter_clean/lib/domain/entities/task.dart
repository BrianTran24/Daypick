// Typed views over the workspace's JSON maps. An extension type adds no wrapper object: the map
// itself is the entity, so fields that other apps write and this app doesn't know about are kept.
import '../../core/json.dart';

/// A GitHub account as stored in tasks and the workspace: {id, login}.
extension type Member(Json json) {
  int get id => json['id'] as int;
  String get login => json['login'] as String;
}

/// A colored task tag: {name, color}.
extension type Tag(Json json) {
  Tag.of(String name, String color) : this(<String, dynamic>{'name': name, 'color': color});
  String get name => json['name'] as String;
  String get color => json['color'] as String;
}

extension type Task(Json json) {
  String get id => json['id'] as String;
  String get title => json['title'] as String;
  String get notes => json['notes'] as String;

  /// The deadline day as yyyy-mm-dd, or '' for none.
  String get day => json['day'] as String;

  /// The deadline time in minutes after midnight.
  int get due => json['due'] as int;

  /// 0 = High, 1 = Medium, 2 = Low.
  int get priority => json['priority'] as int;

  /// The id of the board column (list) the task is in. 0, 1 and 2 are To Do, In Progress, Done.
  int get status => json['status'] as int;
  num get rank => json['rank'] as num;
  int? get createdAt => json['createdAt'] as int?;
  bool get done => status == 2;

  List<Tag> get tags => [for (final t in (json['tags'] as List?) ?? const []) Tag(t as Json)];
  Member? get assignee => json['assignee'] == null ? null : Member(json['assignee'] as Json);
  List<Member> get additionalAssignees =>
      [for (final m in (json['additionalAssignees'] as List?) ?? const []) Member(m as Json)];

  /// The main assignee first, then the others.
  List<Member> get assignees => [if (assignee != null) assignee!, if (assignee != null) ...additionalAssignees];
}
