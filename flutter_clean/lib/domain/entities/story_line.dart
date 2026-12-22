import '../../core/json.dart';
import 'task.dart';

extension type Branch(Json json) {
  static const mainId = 'main';

  String get id => json['id'] as String;
  String get name => json['name'] as String;
  bool get isMain => id == mainId;
  int? get colorSlot => json['colorSlot'] as int?;
  String? get parentTaskId => json['parentTaskId'] as String?;

  /// Every task stored on the branch, including those inherited from the main line ([base]).
  List<Task> get tasks => [for (final t in json['tasks'] as List) Task(t as Json)];

  /// The tasks a branch inherited from the main line when it was created.
  List<Task> get base => [for (final t in (json['base'] as List?) ?? const []) Task(t as Json)];

  /// The tasks that belong to this branch itself.
  List<Task> get ownTasks {
    final inherited = base.map((t) => t.id).toSet();
    return [for (final t in tasks) if (!inherited.contains(t.id)) t];
  }

  Task? task(String? id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  bool inherits(String id) => base.any((t) => t.id == id);
}

/// A board column: {id, name}. Ids 0, 1 and 2 always exist.
extension type BoardColumn(Json json) {
  int get id => json['id'] as int;
  String get name => json['name'] as String;
  int? get nameChangedAt => json['nameChangedAt'] as int?;
}

/// One main line of a story. A story is the set of lines that share a [storyId].
extension type StoryLine(Json json) {
  /// '默认主线' (Default main line) is the stored fallback title. The Mac app uses the same value.
  static const defaultLineName = '默认主线';

  String get id => json['id'] as String;

  /// The story's display name, the same on every line of the story.
  String get name => json['name'] as String;

  /// The id shared by every main line of one story.
  String get storyId => storyIdOf(json);
  String? get lineName => json['lineName'] as String?;
  dynamic get nameChangedAt => json['nameChangedAt'];

  List<Branch> get branches => [for (final b in json['branches'] as List) Branch(b as Json)];
  Branch get main => branches.first;
  List<Json> get events => (json['events'] as List).cast<Json>();
  List<BoardColumn>? get columns =>
      (json['columns'] as List?)?.map((c) => BoardColumn(c as Json)).toList();
  List? get columnOrder => json['columnOrder'] as List?;

  Branch? branch(String? id) {
    for (final b in branches) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// Every task the line owns, on every branch.
  int get taskCount => branches.fold(0, (n, b) => n + b.ownTasks.length);
}

/// The story a raw line belongs to: its spaceId, or its own id for a single-line story.
dynamic storyIdOf(dynamic line) => line['spaceId'] ?? line['id'];
