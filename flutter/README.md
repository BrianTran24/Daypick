# Daypick (Flutter)

A Flutter version of Daypick for **Windows** and **macOS** desktop. It is a port of the Windows
preview in `../windows/app` and reads and writes the same data:

- Board, Branches, Heatmap and Calendar views, tags, priorities, deadlines, assignees and
  drag-and-drop between lists.
- Encrypted GitHub sync in the same `DPK1` format the Mac app uses (PBKDF2-SHA256 with 600,000
  rounds, then AES-256-GCM), so a repository can be shared with the Mac and Windows apps.
- Encrypted `.enc` backups that open in the other apps, and the other way round.
- English UI, light and dark appearance.

The workspace is stored encrypted in the application support folder. Its key is kept in the
Windows Credential Manager or the macOS Keychain.

## Set up

This folder holds the Dart sources only. Generate the Windows and macOS runner projects once:

```sh
cd flutter
flutter create --platforms=windows,macos --project-name daypick .
flutter pub get
```

`flutter create` leaves `lib/` and `pubspec.yaml` as they are and adds the `windows/` and `macos/`
folders. On macOS the app also needs two entitlements (outgoing network and Keychain access):

```sh
python3 tool/patch_macos.py
```

The Keychain entitlement needs a signing identity: open `macos/Runner.xcworkspace` once, pick your
team under Signing & Capabilities, then run.

Then run it:

```sh
flutter run -d windows     # or: flutter run -d macos
flutter test               # model tests run in seconds; the crypto tests take a little longer
```

## Layout

| Path | What it does |
| --- | --- |
| `lib/model.dart` | Workspace rules: validation, tasks, branches, three-way merge |
| `lib/github.dart` | GitHub device sign-in and the REST calls used for sync |
| `lib/sync.dart` | `DPK1` encryption, repository catalog, synchronization |
| `lib/service.dart` | Every user action, run one at a time against a copy of the state |
| `lib/storage.dart` | Encrypted local workspace file |
| `lib/app_controller.dart` | UI state, filters, 30-second auto-sync |
| `lib/ui/` | Screens and dialogs |

## Notes

- Stored values shared with the Mac app (activity kinds such as `新增`, the main-line name `任务`,
  the default list names) stay in Chinese on purpose, exactly as in the Windows app.
- Unknown fields written by other apps are preserved: workspace data is kept as plain JSON maps.
- Key derivation runs in a background isolate. In pure Dart it takes a few seconds per unlock.
- GitHub sign-in uses the public OAuth Client ID in `lib/config.dart` (the same one as
  `macos/Info.plist`).
