<img src="docs/daypick.png" alt="Daypick app icon" width="100" align="right">

# Daypick

Daypick is a macOS task manager that works offline. Move today's tasks along on a board, schedule deadlines on a calendar, and use the main line and branch graph to look back at how a project went from dividing up the work to finishing it.

Tasks are saved on this Mac by default. There is no account to register and no server to deploy. When you need to work across devices, you can sync selected stories, encrypted, to a GitHub repository.

[Let AI install and set it up](#let-ai-install-and-set-it-up) · [Installation](#installation) · [Updating the app](#updating-the-app) · [Quick start](#quick-start) · [GitHub sync](#github-sync) · [Backup and restore](#backup-and-restore)

## Source availability and license notice

The source code of Daypick is public for non-commercial use only. This project and its source code may not be used for commercial purposes.

## Let AI install and set it up

Copy the whole block below to an AI assistant that can operate this Mac. **Send it as it is**, and it will use the "Moving to a New Home" example to create 1 main line, 2 branches and 3 task cards.

**To use your own project**, add one sentence at the end of the prompt, for example: "I need to launch a personal website within two weeks, and content preparation and page development can run at the same time."

```text
Please install and open Daypick on this Mac, and set up my first story and task board.
If you can't operate my computer, guide me step by step and mark which steps haven't been done yet.

1. Install and launch
First confirm that the system is macOS 14 or later. If Daypick is already installed, just open it and don't overwrite it.
If it isn't installed, prefer the official installer I provide, or go to the project's releases page and choose the latest stable version that suits this Mac.
https://github.com/ltfishchan/Daypick/releases
Verify the universal package with the .sha256 of the same version. If you use Daypick-macOS.zip, before unpacking it verify the matching Ed25519 signature .sig with
DaypickUpdatePublicKey in the repository's macos/Info.plist.
Stop if verification fails. If there is no installer and a build environment is available, build it by following "Install from this repository" in the project README.
The project repository is https://github.com/ltfishchan/Daypick
Install Daypick.app into ~/Applications and open it. I will complete any system authorization or sign-in myself on this Mac.

2. Plan the story
If I attached a project description, use my goals instead of the example below, and break them into a main line, branches that can run in parallel and concrete tasks.
Schedule deadlines by this Mac's date, and use Low, Medium and High for priority (P3, P2, P1). If essential information is missing, ask for everything in one go.
If there is no project description, create the story "Moving to a New Home". On each line, the left side is the owner and you should enter only the task text on the right.
Main line "Moving plan" → Confirm the moving date tomorrow 10:00 P1
Branch "Book movers" → Confirm the moving van tomorrow 15:00 P1 // Check the parking spot
Branch "Packing" → Sort seasonal clothes +2d 18:00 P2

3. Create and check in Daypick
Enter things only through the app interface, keep existing data, and don't connect to or commit to a GitHub task repository.
First check for and reuse a story with the same name and the main lines and branches with the same names under it, and skip tasks with the same name on the same line.
If the story doesn't exist, click the story name at the top left → "New Story".
The new story comes with a "Default main line". Click the "…" next to it → "Edit Main Line" to rename it.
Use the + next to "Main line" in the left column to add other main lines. In the "…" of the main line they belong to, choose "New Branch".
Select the target main line or branch, click the + under "To Do" on the board, enter the task text, check the ownership and press ⌘↩ to add it.
Finally select the main line and check each task's ownership, deadline and priority on the board.
Tell me what was added and what was skipped, and suggest which task I should do first.
```

## Installation

The universal installer supports macOS 14 or later and includes both the Apple silicon and Intel architectures.

### If you already have an installer

Double-click `Daypick-VERSION-buildBUILD-universal.pkg` and follow the prompts to install into your personal Applications folder. If you have a ZIP instead, unpack it and drag `Daypick.app` into your personal Applications folder. Press ⌘ Space and search for Daypick to launch it. The current app uses an ad-hoc signature, the PKG is unsigned and nothing is notarized by Apple. Use only installers from a trusted source.

Local use and encrypted backups need neither Git nor Xcode. The first time you use GitHub sync, the app checks for the system Git. If it reports that Git is missing, click "Install Command Line Tools…" and confirm in the macOS prompt. After the installation, return to the sync window or click "Detect Again". You still need to set up access to your GitHub repository separately.

### Install from this repository

On a Mac, get Git and [Xcode](https://developer.apple.com/xcode/) (with the macOS 26 SDK or newer) ready. The first time you use Xcode, open it and finish installing its components.

Open Terminal and run the following commands in order.

```bash
git clone https://github.com/ltfishchan/Daypick.git
cd Daypick
make build
open dist/macos
```

If you downloaded and unpacked the project with GitHub's **Code → Download ZIP**, go to the unpacked folder in Terminal and start with `make build`.

After Finder opens, drag `Daypick.app` into your personal Applications folder. The default build uses this machine's architecture.

**Package by double-clicking** With Xcode ready, double-click `Package Daypick.command` in the project root. The script reads the version and build numbers in `macos/Info.plist`, builds an Apple silicon and Intel universal package from the saved source (including uncommitted changes), and opens this run's output folder in Finder when it finishes.

- When the release machine has the signing key, it produces the full set of 5 release assets in `dist/macos/releases/vVERSION/buildBUILD/`. It stops if signing or verification fails.
- When no key is configured, it produces a local universal PKG, ZIP and SHA-256 manifest in `dist/macos/local/vVERSION/buildBUILD/`. Running `make package` also produces these 3 files directly.
- Packaging again with the same version and build number creates a new directory, for example `build2-2`. The script never changes the version number, installs the app or uploads files. For details see [Releasing Mac updates](MACOS.md#releasing-mac-updates).

The app, workspace reading and writing, repository merging and the development preview are all written in Swift, and no third-party dependencies need to be downloaded. Run `make test` to run the native tests and the compatibility checks for old data. Run `make live` to preview the interface in a separate workspace.

## Updating the app

Click "Daypick → Check for Updates…" in the macOS menu bar, or open the avatar menu at the top right. When a new version is found, click "Download Update", and once the signature is verified click "Install and Restart". The app replaces itself in place and reopens, and the workspace and repository settings are kept. If you have a new task that hasn't been committed, deal with the draft first.

App updates come from [Daypick's GitHub releases page](https://github.com/ltfishchan/Daypick/releases) and are independent of the task sync repository. When the release repository is private, you need read access to it. For an older version that has no update entry yet, quit the app first and then replace the old version with the new one.

## Quick start

**Switching language** Click the avatar at the top right → "Language", or open Daypick → Language in the menu bar. By default it follows the system, and you can choose 简体中文, 繁體中文 or English manually. The choice takes effect immediately and is saved only on this Mac. Existing tasks, tags and custom names keep their original text.

Quick entry works in English as well. For example, entering `Review tomorrow 15:00 P1 // Bring notes` creates a high-priority task due tomorrow at 15:00. Dates also support `today`, `+2d`, `今天`, `明天`, `后天` and `後天`.

Take "Moving to a New Home" as an example. You can build the whole project as one **story**, use the **main line** to schedule the move, and use two **branches**, "Packing" and "Book movers", to manage the parallel work separately.

1. **Plan the project**. Click the story name at the top left and choose "New Story". Next to the main line on the left, click "…" → "New Branch". Selecting the main line shows the tasks of the main line and all active branches, and selecting a branch shows only that branch's own tasks.
2. **Add tasks**. Select "Book movers", click the **＋** under "To Do", or press `⌘N`. Enter `Confirm the moving van tomorrow 15:00 P1 // Check the parking spot` and press `⌘↩` to add it quickly. A new task needs a deadline. If you enter only a date, the deadline defaults to 23:59 on that day.
3. **Move tasks forward**. Drag a card to "In Progress" or "Done", and drag within a list to reorder. Click a card to change its name, assignees, deadline, priority, tags and notes on the right, and changes are saved on this Mac automatically. Click a list name or icon to edit the list, and use "Add List" at the far right to add a new one.
4. **Complete a branch**. Click the "…" next to a branch → "Complete Branch". If any tasks are unfinished, they are completed together after you confirm. An archived branch turns gray in the branch graph and rejoins the main line after its last task. Click a gray node to see a read-only view of it at that time.

| View | Shortcut | What you can do |
| --- | --- | --- |
| Board | `⌘1` | Organize tasks by status and drag cards to move progress |
| Branches | `⌘2` | The timeline skips dates with no nodes, branches fork from their creation day, and icons line up with task deadlines. Click an icon to open its details, and switch to "History" to look back at the history |
| Heatmap | `⌘3` | Find the dates where deadlines cluster and see that day's schedule |
| Calendar | `⌘4` | View deadlines by day, week or month, and click "Today" to return to today |

## GitHub sync

If you only use Daypick on this Mac, you can skip this section. Only stories marked **Shared**, with their main lines, branches, tasks and history, are uploaded. After you join someone else's repository, both your existing personal stories and newly created stories stay on this Mac. It is best to [create a separate private repository](https://github.com/new) for your personal data and confirm that the GitHub account you sign in with can read and write it.

### Connecting for the first time

1. Click the avatar at the top right → "Link Repository…". Connected repositories are listed at the top.
2. Enter `owner/repository` or paste the repository address, sign in to GitHub, and click "Connect with GitHub". You can also click "New Repository".
3. For a new repository, set and confirm a separate encryption passphrase of at least 12 characters. For a repository that already has data, enter the original passphrase. Click "Continue", check the repository and click "Confirm Connection".
4. Go back to the avatar → "All Repositories", expand the repository and open "Choose Stories". Select the stories to join and click "Sync".

Keep the encryption passphrase somewhere safe. You will need to enter it again on a new device. Daypick stores the encrypted snapshots on the `daypick-sync` branch of the data repository, in a file named `daypick.enc`.

### Sign in to GitHub first, then join other people's stories

You don't need to connect a repository first. Click the avatar at the top right → "Sign In to GitHub" and finish verification in the browser as prompted, and you can see your invitations. Browser sign-in requests the permissions needed for invitations, repository sync and collaboration. After you confirm a repository connection, joining a story can reuse this authorization and verify the collaboration permissions at the same time. For details see [Browser sign-in setup](MACOS.md#github-browser-sign-in).

After you accept an invitation, enter the encryption passphrase the inviter gave you and you can choose stories. Joining reuses the GitHub sign-in authorization. Sync needs the system Git.

Click the avatar → "Sign Out" and confirm to clear only that account's shared stories, connections and Daypick credentials from this Mac. Sync the changes you want to keep before you sign out, because drafts and unsynced changes of those shared stories are lost. Private local stories, other accounts with their drafts and the remote contents on GitHub are all kept.

### Received repository invitations

Click the avatar at the top right → "Received Invitations". Daypick now uses GitHub browser sign-in everywhere and no longer supports manual tokens. The first upgrade clears the old GitHub credentials that Daypick had saved, so sign in again as prompted. Your stories and workspace encryption passphrases are both kept.

Invitations are checked when the app opens, when it returns to the foreground and every minute while it runs. When a red dot appears on the avatar, click the avatar to see the repository, the inviter and the permission, and accept or decline directly. If you have many invitations, open "Received Invitations" to see them all. After you accept, the passphrase box for that repository opens automatically. Enter the workspace passphrase from the inviter and press Return, select the stories to join, and click "Join Stories", and the first selected story opens. Existing repositories and local stories are all kept. After you cancel or a load fails, click "Connect" from the avatar menu or "Received Invitations" to retry.

### Using several repositories at once

- Avatar → "Link Repository…" shows the connected repositories or lets you connect another. The submenu of each repository under avatar → "All Repositories" lets you "Choose Stories" or disconnect. After write access for managing is confirmed, "Manage Collaborators…" also appears. In "Choose Stories", select the stories to link or join and click "Sync".
- The assignee control of a local story and "Link Repository…" in the story switcher open the same flow. After you pick a repository, you can publish this story under its existing name, or link the same story in the repository. Both actions need confirmation.
- Only existing stories whose identifiers and decrypted contents are both the same are listed. When nothing matches, only the option to publish the current story is offered. A loading state appears while a saved passphrase is used, and you're prompted when a passphrase is needed.

### Everyday updates

- Click "Update current story" at the top right of the window to sync the current shared story without choosing a repository. Other stories in the same repository keep their own changes and update hints. While updating, the button turns yellow and spins, and the story being updated is shown at the top right.
- After the last change to a shared story is saved, if 30 seconds pass with no new changes, Daypick syncs the story you changed automatically. Switching stories doesn't change the sync target. Local stories and uncommitted input drafts are never uploaded. Different fields are each kept, and for the same field the newer change wins.
- Avatar → "All Repositories" → the repository → "Choose Stories" lets you keep linking local stories or join new repository stories. After you leave B and C, only A is kept, and later updates won't rejoin B and C. After you leave every story, updates for that repository are paused, and you can still choose stories again.
- Once stories are linked, only remote changes to the linked stories or pending invitations light the avatar's red dot. If you linked only A, other people's changes to B and C won't alert you. When automatic sync fails, your changes stay on this Mac and you can retry manually.
- **Old repositories** need to read the existing whole encrypted snapshot the first time they are converted. After you confirm the conversion, the repository uses an encrypted catalog and separately encrypted stories, and old clients can't read the new format. Have all collaborators upgrade first. Choosing stories controls only the local sync scope, while repository permissions and the encryption passphrase are still shared by the whole repository.

## Backup and restore

A local backup contains both local and shared stories. Restoring a full backup disconnects the repository connections, and the repository contents are kept. Click the avatar → "Local Backup…" and choose "Export Encrypted Backup…". To restore, choose "Import Encrypted Backup…", enter the passphrase you used when exporting, check the preview and then confirm the replacement.

The local working files are stored as plain text in `~/Library/Application Support/Daypick/`. You can find them through "File" → "Show Data Folder in Finder". To move to another computer, use an encrypted backup or repository sync.

For more, see the [Daypick manual](MACOS.md), including multi-person assignment, change attribution and handling sync conflicts.

## Flutter version

The `flutter/` folder holds a Flutter port of the app for Windows and macOS desktop. It reads and writes the same encrypted backups and GitHub sync repositories as the native Mac app and the Windows preview. See [flutter/README.md](flutter/README.md) to set it up and run it.
