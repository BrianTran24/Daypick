#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/daypick-tests.XXXXXX")"
git init --bare --quiet "$temp/remote.git"
node --input-type=module - "$temp" <<'JS'
import {writeFileSync} from 'node:fs'
import {seed} from './src/model.js'
import {seal} from './src/vault.js'
const data=seed('2026-12-14')
for(const label of ['A','B','C']){
 data[0].name='private-demo-'+label
 writeFileSync(process.argv[2]+'/'+label+'.enc',await seal(data,'test-only-daypick'))
}
JS
xcrun swiftc -swift-version 5 -D DAYPICK_TEST macos/Git.swift tests/GitTests.swift -o "$temp/test"
"$temp/test" "$temp"
git --git-dir="$temp/remote.git" show daypick-sync:daypick.enc >"$temp/remote.enc"
cmp "$temp/B.enc" "$temp/remote.enc"
git --git-dir="$temp/remote.git" log --all --format="%an <%ae> · %s" --name-only
node --input-type=module - "$temp" <<'JS'
import {readFileSync} from 'node:fs'
import {unseal} from './src/vault.js'
import assert from 'node:assert/strict'
const data=await unseal(new Uint8Array(readFileSync(process.argv[2]+'/remote.enc')),'test-only-daypick')
assert.equal(data[0].name,'private-demo-B')
console.log('Encrypted remote snapshot and conflict protection passed')
JS
