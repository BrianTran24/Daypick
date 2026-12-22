import '../domain/repositories/device_services.dart';
import '../domain/usecases/account/account_use_cases.dart';
import '../domain/usecases/backup/backup_use_cases.dart';
import '../domain/usecases/sharing/sharing_use_cases.dart';
import '../domain/usecases/tasks/task_use_cases.dart';
import '../domain/usecases/workspace/watch_workspace.dart';
import '../domain/usecases/workspace/workspace_use_cases.dart';

/// Every use case the UI can call, built once in [buildDependencies].
class UseCases {
  UseCases({
    required this.watch,
    required this.toggleTheme,
    required this.selectLine,
    required this.createStory,
    required this.createMainLine,
    required this.createBranch,
    required this.saveTask,
    required this.deleteTask,
    required this.signIn,
    required this.signOut,
    required this.listInvitations,
    required this.answerInvitation,
    required this.createRepository,
    required this.connectRepository,
    required this.disconnectRepository,
    required this.loadCatalog,
    required this.joinStory,
    required this.publishStory,
    required this.syncStory,
    required this.listCollaborators,
    required this.inviteCollaborator,
    required this.saveSignature,
    required this.exportBackup,
    required this.importBackup,
    required this.links,
  });

  final WatchWorkspace watch;
  final ToggleTheme toggleTheme;
  final SelectLine selectLine;
  final CreateStory createStory;
  final CreateMainLine createMainLine;
  final CreateBranch createBranch;
  final SaveTask saveTask;
  final DeleteTask deleteTask;
  final GitHubSignIn signIn;
  final SignOut signOut;
  final ListInvitations listInvitations;
  final AnswerInvitation answerInvitation;
  final CreateRepository createRepository;
  final ConnectRepository connectRepository;
  final DisconnectRepository disconnectRepository;
  final LoadCatalog loadCatalog;
  final JoinStory joinStory;
  final PublishStory publishStory;
  final SyncStory syncStory;
  final ListCollaborators listCollaborators;
  final InviteCollaborator inviteCollaborator;
  final SaveSignature saveSignature;
  final ExportBackup exportBackup;
  final ImportBackup importBackup;
  final LinkLauncher links;
}
