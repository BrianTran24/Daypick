// The composition root: the only place that knows every layer and wires the concrete data sources
// into the domain's interfaces.
import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../data/crypto/dpk1_cipher.dart';
import '../data/local/encrypted_workspace_store.dart';
import '../data/languages/file_language_store.dart';
import '../data/languages/tms_language_source.dart';
import '../data/notifications/http_notification_server.dart';
import '../data/notifications/secure_server_login_store.dart';
import '../data/platform/device_services_impl.dart';
import '../data/remote/github_account.dart';
import '../domain/repositories/device_services.dart';
import '../domain/repositories/github_gateway.dart';
import '../domain/repositories/workspace_store.dart';
import '../domain/session/repository_access.dart';
import '../domain/session/workspace_session.dart';
import '../domain/usecases/account/account_use_cases.dart';
import '../domain/usecases/backup/backup_use_cases.dart';
import '../domain/usecases/languages/languages.dart';
import '../domain/usecases/notifications/server_connection.dart';
import '../domain/usecases/sharing/sharing_use_cases.dart';
import '../domain/usecases/tasks/task_use_cases.dart';
import '../domain/usecases/workspace/watch_workspace.dart';
import '../domain/usecases/workspace/workspace_use_cases.dart';
import '../l10n/bundled_release.dart';
import 'use_cases.dart';

/// Opens the languages on this computer. Damaged or missing files mean English.
Future<Languages> buildLanguages() async =>
    Languages.open(await FileLanguageStore.open(), TmsLanguageSource(tmsUrl, tmsProject, tmsSigners), bundledRelease: bundledRelease);

/// Opens the connection to the notification server, if this computer has one.
Future<ServerConnection> buildServerConnection() =>
    ServerConnection.open(const SecureServerLoginStore(), HttpNotificationServer.new);

/// Opens the local workspace and builds every use case. Throws an AppError when the workspace
/// can't be unlocked; the original file is never overwritten.
Future<UseCases> buildDependencies({
  WorkspaceStore? store,
  GitHubGateway? github,
  required BackupFiles backupFiles,
  LinkLauncher links = const UrlLinkLauncher(),
  http.Client? client,
}) async {
  const cipher = Dpk1Cipher();
  final workspaceStore = store ?? await EncryptedWorkspaceStore.open();
  final session = WorkspaceSession(workspaceStore, await workspaceStore.load());
  if (session.isNew) await session.persist();
  final gateway = github ?? GitHubGatewayImpl(githubClientId, cipher, client);
  final access = RepositoryAccess(gateway);

  return UseCases(
    watch: WatchWorkspace(session),
    toggleTheme: ToggleTheme(session),
    selectLine: SelectLine(session),
    createStory: CreateStory(session),
    createMainLine: CreateMainLine(session),
    createBranch: CreateBranch(session),
    saveTask: SaveTask(session, access),
    deleteTask: DeleteTask(session),
    signIn: GitHubSignIn(session, gateway),
    signOut: SignOut(session),
    listInvitations: ListInvitations(session, access),
    answerInvitation: AnswerInvitation(session, access),
    createRepository: CreateRepository(session, access),
    connectRepository: ConnectRepository(session, access),
    disconnectRepository: DisconnectRepository(session),
    loadCatalog: LoadCatalog(session, access),
    joinStory: JoinStory(session, access),
    publishStory: PublishStory(session, access),
    syncStory: SyncStory(session, access),
    listCollaborators: ListCollaborators(session, access),
    inviteCollaborator: InviteCollaborator(session, access),
    saveSignature: SaveSignature(session, access),
    exportBackup: ExportBackup(session, cipher, backupFiles),
    importBackup: ImportBackup(session, cipher, backupFiles),
    links: links,
  );
}
