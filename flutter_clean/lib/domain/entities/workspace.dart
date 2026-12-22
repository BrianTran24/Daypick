import '../../core/json.dart';
import 'github.dart';
import 'story_line.dart';
import 'task.dart';

/// A connected GitHub repository, stored with the workspace passphrase used to encrypt it.
extension type RepoConnection(Json json) implements RepositoryInfo {
  /// The GitHub user id that connected the repository.
  dynamic get owner => json['owner'];
  String? get pass => json['pass'] as String?;

  /// Display names from the repository catalog, keyed by GitHub user id.
  Map<String, dynamic> get signatures => ((json['signatures'] as Map?) ?? const {}).cast<String, dynamic>();
  set signatures(Map<String, dynamic> v) => json['signatures'] = v;
}

/// A story shared through a repository. [base] is the common ancestor used for three-way merges.
extension type StoryLink(Json json) {
  String get id => json['id'] as String;
  String get repo => json['repo'] as String;
  List get base => json['base'] as List;
  bool get dirty => json['dirty'] == true;
  set dirty(bool v) => json['dirty'] = v;
  int? get last => json['last'] as int?;
}

/// The whole local workspace, including the GitHub token and repository passphrases.
extension type Workspace(Json json) {
  List<StoryLine> get lines => [for (final l in json['lines'] as List) StoryLine(l as Json)];
  List<Json> get rawLines => (json['lines'] as List).cast<Json>();
  set rawLines(List<Json> v) => json['lines'] = v;

  String get selected => json['selected'] as String;
  set selected(String v) => json['selected'] = v;

  bool get dark => json['theme'] == 'dark';
  set dark(bool v) => json['theme'] = v ? 'dark' : 'light';

  Json? get account => json['account'] as Json?;
  set account(Json? v) => json['account'] = v;
  String? get token => account?['token'] as String?;
  Member? get user => account?['user'] == null ? null : Member(account!['user'] as Json);

  List<RepoConnection> get repos => [for (final r in json['repos'] as List) RepoConnection(r as Json)];
  set repos(List<RepoConnection> v) => json['repos'] = [for (final r in v) r.json];
  List<StoryLink> get links => [for (final k in json['links'] as List) StoryLink(k as Json)];
  set links(List<StoryLink> v) => json['links'] = [for (final k in v) k.json];

  RepoConnection? repo(String? name) {
    for (final r in repos) {
      if (r.name == name) return r;
    }
    return null;
  }

  StoryLink? link(dynamic storyId) {
    for (final k in links) {
      if (k.id == storyId) return k;
    }
    return null;
  }

  StoryLine? line(dynamic id) {
    for (final l in lines) {
      if (l.id == id) return l;
    }
    return null;
  }
}
