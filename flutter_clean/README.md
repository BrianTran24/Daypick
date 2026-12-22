# Daypick (Flutter, Clean Architecture)

A rewrite of `../flutter` with the same features, the same stored data and the same `DPK1` sync
and backup format, organized in Clean Architecture layers. It reads and writes the same local
workspace file and the same repositories as the Mac, Windows and original Flutter apps.

## Layers

```
presentation  ──►  domain  ◄──  data
      │              ▲            │
      └──── app (composition root) ┘
```

Dependencies point inward only. `domain` imports nothing from Flutter, `data` or `presentation`;
`data` implements the interfaces `domain` declares; `app/dependencies.dart` is the only file that
knows every layer.

| Path | Layer | What it holds |
| --- | --- | --- |
| `lib/core/` | shared | `AppError`, JSON helpers (`same`, `deepCopy`, number normalizing), dates, ids, config |
| `lib/domain/entities/` | domain | Typed views (Dart extension types) over the workspace JSON: `Workspace`, `StoryLine`, `Branch`, `Task`, `RepoConnection`, `StoryLink`, `StoryCatalog`, `WorkspaceSnapshot` |
| `lib/domain/rules/` | domain | Pure business rules: validation, tasks and branches, three-way merge, the starting workspace, repository names, signatures |
| `lib/domain/repositories/` | domain | Interfaces: `WorkspaceStore`, `EnvelopeCipher`, `GitHubGateway` / `GitHubAccount` / `RemoteRepository` / `SharedStoryStore`, `BackupFiles`, `LinkLauncher` |
| `lib/domain/session/` | domain | `WorkspaceSession` runs actions one at a time on a copy, then validates, saves and publishes it; `WorkspaceDraft`; `RepositoryAccess` |
| `lib/domain/usecases/` | domain | One class per action, grouped by feature: workspace, tasks, account, sharing (connect, join, publish, sync, collaborators, signature), backup |
| `lib/data/crypto/` | data | `Dpk1Cipher`: PBKDF2-SHA256 (600,000 rounds, NFC) + AES-256-GCM |
| `lib/data/local/` | data | `EncryptedWorkspaceStore`: the `DPF1` workspace file, key in Keychain / Credential Manager |
| `lib/data/remote/` | data | GitHub HTTP client, device sign-in, repository API, the `daypick-sync` branch and the encrypted catalog |
| `lib/data/platform/` | data | Open/save dialogs for backups, opening the browser |
| `lib/app/` | composition | `buildDependencies()` and the `UseCases` bundle |
| `lib/presentation/` | presentation | `WorkspaceController` (UI state, filters, 30-second auto-sync), pages, views, dialogs, theme, widgets |

### Why the entities are extension types

Stories written by the Mac app carry fields this app doesn't know. The original kept every story as
plain JSON maps so those fields survive saving and merging. The entities here are
[extension types](https://dart.dev/language/extension-types) over those same maps: typed getters
for the code, no copy and no data loss.

### How an action runs

1. The UI calls a method on `WorkspaceController`, which calls a use case.
2. The use case runs inside `WorkspaceSession.run`, queued behind any other action, on a deep copy of
   the workspace (`WorkspaceDraft`).
3. If the use case calls `commit()`, the copy is validated, saved through `WorkspaceStore`, and only
   then replaces the live workspace. A failure at any step leaves the live workspace unchanged.
4. The session publishes a `WorkspaceSnapshot` (no token, no passphrases) and the id of any shared
   story that became dirty; the controller redraws and schedules its sync.

## Languages

English is built in. The other languages are downloaded from the TMS (`../tms/server`).

- `lib/l10n/app_en.arb` has every text. After changing it run `dart run tool/l10n.dart`. Widgets use
  `c.t.key`; lower layers throw `AppError(Problem.key)`, which `problemText` turns into text.
- The user picks a language in the sidebar or the avatar menu. The app checks for a new release at
  startup, every six hours and when that panel opens, and shows new texts without a restart.
- Every download is checked against a signature (`tmsSigners` in `lib/core/config.dart`) and a hash.
  Older releases are refused. Offline, the app uses what it has; missing texts show in English.
- Languages are kept in the `languages` folder next to the workspace file, never in the workspace.
- `dart run tool/package.dart windows` takes the English of the latest release, builds, and records
  the app version on the TMS. The address is `http://localhost:8080` unless `--tms` is given.

## Set up

The Windows runner is included. For macOS, generate the runner once:

```sh
cd flutter_clean
flutter create --platforms=macos --project-name daypick .
flutter pub get
python3 tool/patch_macos.py      # macOS only: network, Keychain and file-dialog entitlements
```

The Keychain entitlement needs a signing identity: open `macos/Runner.xcworkspace` once, pick your
team under Signing & Capabilities, then run.

```sh
flutter run -d windows     # or: flutter run -d macos
flutter test               # the DPK1 tests take a few seconds each (600,000 PBKDF2 rounds)
```

The package name is still `daypick` and the secure-storage key is unchanged, so this app opens the
workspace the original Flutter app saved on the same computer.

## Tests

| File | What it covers |
| --- | --- |
| `test/domain/story_rules_test.dart` | Validation, task edits and activity kinds, unknown fields kept, branches, merge, repository names |
| `test/domain/use_cases_test.dart` | Use cases end to end with in-memory fakes: tasks, failed saves, sign-in, two computers sharing and syncing a story, merge conflicts, assignees, signatures |
| `test/data/dpk1_cipher_test.dart` | Opens the Mac legacy backup fixture in `../tests/Fixtures`, rejects tampering, round trip |
| `test/data/workspace_store_test.dart` | The encrypted local file, and that a file without its key is never overwritten |
| `test/domain/languages_test.dart`, `test/data/languages_test.dart` | Choosing and updating languages, offline use, signatures, damaged files |
| `test/presentation/app_smoke_test.dart` | Every view renders; a task is created from the editor; the app switches language |

`test/support/fakes.dart` has the in-memory store, a fast cipher and a fake GitHub used by the tests.

## Notes

- Stored values shared with the Mac app (activity kinds such as `新增`, the main-line name `任务`,
  the default list names) stay in Chinese on purpose, exactly as before. The Quick Start tasks are the
  user's data and stay in the language they were created in.
- Fixed while rewriting: in the original, `line()` built its `branches` and `events` lists with
  literals that Dart typed as `List<Map<String, Object>>` / `List<Map<String, String>>`, so adding a
  branch or an event threw a type error. That broke the starting workspace on first launch and 3 of
  the 6 original model tests. `newLine()` now types those lists as JSON maps.
- On Flutter 3.47 and later, `flutter analyze` reports `package:flutter/material.dart` as deprecated
  (it moved to `material_ui`). The original has the same notices; the import is kept so the app
  still builds on older Flutter versions.
