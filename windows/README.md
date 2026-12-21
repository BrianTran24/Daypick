# Daypick Windows Preview

For Windows 10 / 11 x64, with an English interface. Unpack the whole ZIP into a folder on this PC and open Daypick.exe. Keep the resources, locales and DLL files next to it. This preview package has no Windows code signing and no automatic updates, so try it with a test repository first. The main program ships with its own runtime, so you don't need to install Git, Node.js or Python to use it.

## Working with the Mac app

1. You can use it offline right away. New records in a local story use the currently signed-in GitHub account, and no updater is recorded when you're signed out. A new workspace shows "Quick Start". You can create a local story from the story menu. The board supports dragging, assignees, tags and deadlines, and there are also the branch graph, heatmap and calendar. Ctrl+N creates a task and Ctrl+F searches.
2. Click "Sign in to GitHub" and complete the device authorization with your GitHub account in the system browser. The app shows a short-lived code only on this PC, so don't forward it. An existing Mac repository can be used with the same account, and collaborators can see and accept invitations from the account menu.
3. In "Link Repository", choose "Connect another repository" and enter owner/repo and the workspace passphrase used on the Mac. Collaborators should pass the passphrase on to you through a separate secure channel, and never enter your GitHub password. When you create a private repository, set and confirm a passphrase of at least 12 characters and keep it safe. An existing empty Git repository must have its default branch initialized first.
4. Go to the repository's "Choose Story", select a story and confirm that you want to join it. Only the selected story is added to this PC. To start sharing from Windows, open the local story first, then choose the target repository, choose the story, publish and confirm. What is published includes all of the story's main lines, branches, tasks and history.
5. See the members in "Collaborators and My Signature". With write access you can save your own signature into the initialized encrypted catalog. With admin and write access you can invite new collaborators. When you edit a task in a linked story, click "Choose collaborators" to assign several people.
6. Keep the window open after editing, and after 30 idle seconds it tries to sync the story you changed. Dialogs, dragging or other actions may postpone the sync. To send your changes right away or read new content from the other side, click "Sync" on that story. If it fails, your local changes are kept, and you can try again after fixing the cause.

## Data and compatibility

- The local workspace and credentials are encrypted with Electron safeStorage and stored in the application data folder of the current Windows user. You can't move to another computer just by copying the workspace file. Use "Encrypted Backup" to export all stories, which doesn't include account and repository credentials. When an import meets a duplicate ID, the whole batch stops.
- Only the daypick-sync branch is updated, using the same DPK1 encryption and format 2 catalog as the Mac. The old whole-repository snapshot is read-only, so upgrade it with the Mac app first. A single encrypted file is limited to 32 MiB.
- Independent changes to different fields merge automatically. A conflict on the same field, a delete-versus-edit conflict, an ID conflict or a change in the repository version stops the sync. Export a backup from both sides and review the changes first, and don't simply discard either copy. Disconnecting keeps the local story, which is no longer uploaded afterwards. Linking the same ID again requires the contents to match.
- After you confirm, signing out removes the GitHub sign-in, the repository connections and the synced shared stories from this PC. Signing out is blocked while there are unsynced changes. Private local stories and the remote repositories are kept.
- This release first provides cross-platform sync and collaboration. It doesn't yet cover all of the Mac app's features, such as history playback, branch merging, global tag management and in-app updates.

## Build from source

In the windows folder of the full source, use Node.js 22 or later, npm and Python 3.10 or later. The tests also need Git.

    npm ci --ignore-scripts
    npm test
    py -3 package.py

On macOS, use python3 package.py instead. The build script verifies the digest of the pinned Electron download, reads the public OAuth Client ID from macos/Info.plist and reads the app icon from docs/daypick.png. You can point DAYPICK_ELECTRON_ZIP at an official archive you have already downloaded. The output goes to dist/windows/vVERSION/buildNUMBER and contains a ZIP and a SHA-256 checksum file.

On a Mac, run bash windows/tests/bridge.sh from the project root to additionally compile the Swift interoperability test and run the full tests. A plain npm test skips it. The tests use a temporary Git repository and a simulated GitHub API, and never touch a real account.
