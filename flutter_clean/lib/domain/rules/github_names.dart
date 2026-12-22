import '../../core/errors.dart';
import '../entities/task.dart';
import 'validation.dart';

/// Normalizes a repository address (owner/name, an https URL or an SSH address) to lowercase owner/name.
String repoName(dynamic input) {
  var name = '$input'.trim();
  name = name.replaceFirst(RegExp(r'^(https://github\.com/|git@github\.com:)', caseSensitive: false), '');
  name = name.replaceFirst(RegExp(r'/$'), '');
  name = name.replaceFirst(RegExp(r'\.git$', caseSensitive: false), '');
  final ok = RegExp(r'^[a-z0-9][a-z0-9-]{0,38}/[a-z0-9_.-]{1,100}$', caseSensitive: false).hasMatch(name) &&
      !['.', '..'].contains(name.split('/')[1]);
  check(ok, 'Enter the GitHub owner/repository name.');
  return name.toLowerCase();
}

/// Keeps only {id, login} of a GitHub account, after checking it.
Member person(dynamic u) {
  check(isMember(u), 'Invalid GitHub account.');
  return Member(<String, dynamic>{'id': u['id'], 'login': u['login']});
}

final _repoShortName = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,99}$');
final _githubLogin = RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,38}$');

void checkNewRepositoryName(String name) => check(_repoShortName.hasMatch(name),
    'Repository names can only use letters, digits, dots, underscores and hyphens.');

void checkGitHubLogin(String login) => check(_githubLogin.hasMatch(login), 'Enter a valid GitHub username.');

