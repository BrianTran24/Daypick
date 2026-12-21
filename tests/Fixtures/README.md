# Workspace compatibility fixtures

These files come from Daypick's test and demo data from before the migration, and contain no user workspaces. You don't need to run an old version to test. Use `gzip -dc FILE` to view the compressed JSON Lines.

- `legacy-workspace.json` and `legacy-backup.base64` are the same demo workspace and its DPK1 encrypted backup. The fixed test passphrase is in `StorageTests.swift`. The tests compare the decrypted records and rebuild the ciphertext with the original salt and nonce, checking every byte.
- `migration.jsonl.gz` records 78 results from the old version, in the command order of `MigrationTests.swift`, including rejection reasons, extension fields and graph data.
- `commands.jsonl.gz` comes from 26 parallel-branch tests and records the initial state, parameters, time, identifiers and result of each of 215 operations. When an old call omitted the updater, the recording assigned that operation a test identity. For a successful old-style single assignment, the recording passed that member in as a verified collaborator. Invalid inputs and rejected results are kept as they were.
- `merges.jsonl.gz` stores 35 sets of common versions, local versions and repository versions, together with the old version's merged records, conflict decisions and win counts.

When you change a format, keep these historical fixtures and add cases that cover the new behavior.
