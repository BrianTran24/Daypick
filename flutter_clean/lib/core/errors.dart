/// What went wrong, in terms the user can act on. Each name is also the key of its text in
/// lib/l10n/app_en.arb; presentation/l10n/problem_text.dart turns it into the chosen language.
enum Problem {
  theStoryDataIsIncompleteOr,
  aValueIsOutsideTheCompatible,
  enterAWorkspacePassphraseOfAt,
  theWorkspaceExceeds32Mb,
  unsupportedEncryptionFormat,
  thePassphraseIsIncorrectOrThe,
  unableToUnlockTheLocalWorkspace,
  theLocalWorkspaceFileIsDamaged,
  saveFailedCheckDiskSpaceAnd,
  theBackupExceeds32Mb,
  signInWasCanceledExpiredOr,
  githubCanTStartSignIn,
  theSignInExpiredTryAgain,
  theStoryWasRemovedFromThe,
  theStoryDoesnTMatchThe,
  theLegacyFullRepositorySnapshotIs,
  aSignatureMustBe1To,
  theInvitationHasChanged,
  theRepositoryAddressHasChangedCheck,
  tooManyCollaborators,
  onlyRepositoryAdminsCanInviteMembers,
  thisUserAlreadyHasRepositoryAccess,
  theSyncBranchContainsOtherFiles,
  theRepositoryHasChangedSyncAgain,
  yourGithubSignInHasExpired,
  githubDeniedAccessCheckPermissionsOrganization,
  repositoryNotFoundOrYouDon,
  theRepositoryIsnTInitializedOr,
  theRepositoryHasBeenUpdatedOr,
  tooManyGithubRequestsTryAgain,
  unableToReachGithubCheckYour,
  githubRequestFailedHttp,
  signInToGithubFirst,
  theListIsTooLongManage,
  enterTheGithubOwnerRepositoryName,
  invalidGithubAccount,
  repositoryNamesCanOnlyUseLetters,
  enterAValidGithubUsername,
  bothSidesMadeIncompatibleChangesBoth,
  useADifferentBranchName,
  editInheritedTasksOnTheMain,
  enterATaskTitle,
  chooseADeadline,
  aMainLineIdConflictsWith,
  theMainLineNameIsInvalid,
  connectARepositoryFirst,
  theRepositoryOrAccountHasChanged,
  theMainLineDoesnTExist,
  theAccountDoesnTMatchSign,
  thereAreUnsyncedChangesSyncFirst,
  theBackupContainsStoryIdsThat,
  thisRepositoryIsAlreadyConnected,
  forAnEmptyRepositoryEnterThe,
  theRepositoryHasBeenUpdatedChoose,
  thisStoryIsAlreadyLinked,
  aLocalStoryWithTheSame,
  storyIdConflict,
  theRepositoryIsnTWritableOr,
  theLinkHasChangedChooseAgain,
  theSharedStoryNameHasChanged,
  thisAccountDoesnTHaveWrite,
  youDonTHaveWriteAccess,
  publishAStoryFirst,
  theBranchDoesnTExist,
  thisTaskCanTBeEdited,
  theCollaboratorsHaveChangedChooseAgain,
  theMainLineNameAlreadyExists,
  theActionWasnTCompletedCheck,
  languageDownloadFailed;
}

/// An error that is written for the user and is safe to display. [detail] fills the text's
/// placeholder, if it has one.
class AppError implements Exception {
  AppError(this.problem, [this.detail = '']);
  final Problem problem;
  final String detail;
  @override
  String toString() => detail.isEmpty ? problem.name : '${problem.name} ($detail)';
}

/// Throws an [AppError] with [problem] unless [ok].
void check(bool ok, [Problem problem = Problem.theStoryDataIsIncompleteOr]) {
  if (!ok) throw AppError(problem);
}
