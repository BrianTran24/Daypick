/// The public OAuth Client ID of the Daypick GitHub app (the same value as DaypickGitHubClientID in
/// macos/Info.plist). A client ID is public by design; it is not a secret.
const githubClientId = 'Ov23liPsPZqzdo0TjsPT';

/// Encrypted files (sync snapshots and backups) are limited to 32 MB.
const encryptedSizeLimit = 32 * 1024 * 1024;

/// The translation server (../tms/server). Set another address when building:
/// --dart-define=TMS_URL=https://…
const tmsUrl = String.fromEnvironment('TMS_URL', defaultValue: 'http://localhost:8080');
const tmsProject = 'daypick';

/// Ed25519 public keys the app accepts translations from. List the next one here a release before
/// the server switches to it. The private key stays on the server (`tms keygen`).
const tmsSigners = ['7d4PmeKJG+zLiqOWJDz+CUUzbwVjslgj3K94uXjyHyQ='];
