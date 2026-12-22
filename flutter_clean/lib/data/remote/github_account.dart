import 'package:http/http.dart' as http;

import '../../core/errors.dart';
import '../../domain/entities/github.dart';
import '../../domain/entities/task.dart';
import '../../domain/repositories/envelope_cipher.dart';
import '../../domain/repositories/github_gateway.dart';
import '../../domain/rules/github_names.dart';
import 'device_login.dart';
import 'git_repository.dart';
import 'http_client.dart';

class GitHubGatewayImpl implements GitHubGateway {
  GitHubGatewayImpl(this.clientId, this.cipher, [http.Client? client]) : client = client ?? http.Client();

  final String clientId;
  final EnvelopeCipher cipher;
  final http.Client client;

  @override
  DeviceSignIn deviceSignIn() => GitHubDeviceSignIn(clientId, client);

  @override
  GitHubAccount account(String? token) => GitHubAccountImpl(GitHubApi(token, client), cipher);
}

class GitHubAccountImpl implements GitHubAccount {
  GitHubAccountImpl(this._api, this._cipher);
  final GitHubApi _api;
  final EnvelopeCipher _cipher;

  @override
  Future<Member> me() async => person(await _api.call('/user'));

  @override
  Future<List<Invitation>> invitations() async {
    final rows = await _api.list('/user/repository_invitations');
    return [
      for (final i in rows)
        Invitation({
          'id': i['id'],
          'repo': repoName(i['repository']['full_name']),
          'from': i['inviter']?['login'],
        })
    ];
  }

  @override
  Future<void> answerInvitation(int id, String? repo, {required bool accept}) async {
    check((await invitations()).any((i) => i.id == id && i.repo == repo), Problem.theInvitationHasChanged);
    await _api.call('/user/repository_invitations/$id', method: accept ? 'PATCH' : 'DELETE');
  }

  @override
  Future<String> createRepository(String name) async {
    checkNewRepositoryName(name);
    final r = await _api.call('/user/repos', method: 'POST', body: {'name': name, 'private': true, 'auto_init': true});
    return repoName(r['full_name']);
  }

  @override
  RemoteRepository repository(String name) => GitHubRepository(_api, repoName(name), _cipher);
}
