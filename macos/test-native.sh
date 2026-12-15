#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/daypick-native-tests.XXXXXXXX")"
node_modules/.bin/esbuild macos/Domain.js --bundle --format=iife --global-name=Domain --target=safari17 --outfile="$temp/Domain.js"
node --input-type=module - "$temp" <<'JS'
import {writeFileSync} from "node:fs";
import {seed} from "./src/model.js";
import {seal} from "./src/vault.js";
const repos=seed("2026-12-14");
const dir=process.argv[2];
writeFileSync(dir+"/workspace.json",JSON.stringify({repos,sync:{},theme:"system",selection:{repoId:repos[0].id,branchId:"main"}}));
writeFileSync(dir+"/reference.enc",await seal(repos,"备份测试密钥-é-daypick"));
JS
xcrun swiftc -swift-version 5 macos/Git.swift macos/Native/Store.swift macos/Native/BoardReflow.swift macos/Native/RepositorySync.swift macos/Native/RepositoryPeople.swift macos/Native/Vault.swift tests/NativeTests.swift -o "$temp/tests"
"$temp/tests" "$temp"
node --input-type=module - "$temp" <<'JS'
import {readFileSync} from "node:fs";
import assert from "node:assert/strict";
import {unseal} from "./src/vault.js";
const load=async name=>unseal(new Uint8Array(readFileSync(process.argv[2]+"/"+name+".enc")),"备份测试密钥-é-daypick");
assert.deepEqual(await load("native"),await load("reference"));
console.log("DPK1 compatibility verified between the reference implementation and macOS");
JS

git init --quiet --bare "$temp/sync.git"
xcrun swiftc -swift-version 5 -D DAYPICK_TEST macos/Git.swift macos/Native/Store.swift macos/Native/RepositorySync.swift macos/Native/RepositoryPeople.swift macos/Native/Vault.swift tests/RepositorySyncTests.swift -o "$temp/repository-sync"
"$temp/repository-sync" "$temp"
test "$(git --git-dir="$temp/sync.git" ls-tree --name-only daypick-sync)" = daypick.enc
