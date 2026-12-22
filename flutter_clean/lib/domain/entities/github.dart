import '../../core/json.dart';
import 'task.dart';

/// What GitHub reports about a repository and the signed-in user's access to it.
extension type RepositoryInfo(Json json) {
  String get name => json['name'] as String;
  int get id => json['id'] as int;
  bool get isPrivate => json['private'] == true;
  bool get admin => json['admin'] == true;
  bool get write => json['write'] == true;
}

/// A repository collaborator: {id, login, role}.
extension type Collaborator(Json json) implements Member {
  String? get role => json['role'] as String?;
}

/// A pending repository invitation for the signed-in user.
extension type Invitation(Json json) {
  int get id => json['id'] as int;
  String get repo => json['repo'] as String;
  String? get from => json['from'] as String?;
}

/// The code to type on github.com/login/device, and how long to wait before polling.
class DeviceCode {
  const DeviceCode(this.code, this.wait);
  final String code;
  final Duration wait;
}

/// One answer while waiting for device sign-in: either wait again, or a token.
class SignInPoll {
  const SignInPoll.wait(Duration this.wait) : token = null;
  const SignInPoll.granted(String this.token) : wait = null;
  final Duration? wait;
  final String? token;
}

/// A display name shown instead of a GitHub login, shared through the repository catalog.
class Signature {
  const Signature(this.userId, this.name);
  final int userId;
  final String name;
}
