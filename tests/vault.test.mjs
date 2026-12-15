import { test } from "node:test";
import assert from "node:assert/strict";
import { seed, integrate } from "../src/model.js";
import {
  seal,
  unseal,
  to64,
  from64,
  digest,
  canPush,
  validate,
} from "../src/vault.js";
import { pbkdf2Sync, createDecipheriv } from "node:crypto";
const pass = "unit-test-only-密码";
const repos = seed("2026-12-14");
repos[0] = integrate(repos[0], repos[0].branches[1], {});
test("encrypted workspace opens with independent AES-GCM implementation and contains no clear task data", async () => {
  const bytes = await seal(repos, pass);
  const blob = Buffer.from(bytes);
  assert.equal(blob.includes(Buffer.from("设计工作室")), false);
  assert.equal(blob.includes(Buffer.from("首页改版评审")), false);
  assert.equal(blob.includes(Buffer.from(pass)), false);
  const key = pbkdf2Sync(pass, blob.subarray(4, 20), 600000, 32, "sha256");
  const cipher = createDecipheriv("aes-256-gcm", key, blob.subarray(20, 32));
  cipher.setAAD(blob.subarray(0, 32));
  cipher.setAuthTag(blob.subarray(-16));
  const plain = Buffer.concat([
    cipher.update(blob.subarray(32, -16)),
    cipher.final(),
  ]);
  assert.deepEqual(JSON.parse(plain).repos, repos);
  assert.deepEqual(await unseal(from64(to64(bytes)), pass), repos);
  assert.notDeepEqual(
    (await seal(repos, pass)).slice(4, 32),
    bytes.slice(4, 32),
  );
});
test("wrong credentials, altered ciphertext and unsupported files fail closed", async () => {
  const bytes = await seal(repos, pass);
  await assert.rejects(unseal(bytes, "wrong-unit-test-password"), /口令/);
  for (const i of [0, 4, 24, 32, bytes.length - 1]) {
    const copy = bytes.slice();
    copy[i] ^= 1;
    await assert.rejects(unseal(copy, pass));
  }
  await assert.rejects(seal(repos, "1234"));
  assert.throws(() => validate([{ id: "test" }]));
});
test("only a matching base permits push and working data changes alter digest", async () => {
  canPush(undefined, "");
  canPush("abc", "abc");
  assert.throws(() => canPush(undefined, "abc"));
  assert.throws(() => canPush("abc", "xyz"));
  assert.throws(() => canPush("abc", ""));
  assert.notEqual(await digest(repos), await digest(repos.slice(1)));
});
