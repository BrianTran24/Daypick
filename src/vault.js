import { validate } from "./validate.js";
export { validate };

// DPK1 | salt (16 bytes) | IV (12 bytes) | AES-GCM ciphertext and tag.
// The version fixes the KDF and work factor. The entire header is authenticated.
const utf8 = new TextEncoder();
const magic = utf8.encode("DPK1");
const max = 32 * 1024 * 1024;
async function key(password, header) {
  if (password.trim().length < 12)
    throw Error("请使用至少 12 个字符的独立同步口令。");
  const base = await crypto.subtle.importKey(
    "raw",
    utf8.encode(password.normalize("NFC")),
    "PBKDF2",
    false,
    ["deriveKey"],
  );
  return crypto.subtle.deriveKey(
    {
      name: "PBKDF2",
      hash: "SHA-256",
      salt: header.slice(4, 20),
      iterations: 600000,
    },
    base,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}
function algorithm(header) {
  return {
    name: "AES-GCM",
    iv: header.slice(20),
    additionalData: header,
    tagLength: 128,
  };
}
export async function seal(repos, password) {
  const header = crypto.getRandomValues(new Uint8Array(32));
  header.set(magic);
  const clear = utf8.encode(JSON.stringify({ version: 1, repos }));
  if (clear.length + 48 > max)
    throw Error("当前版本支持最大 32 MB 的同步文件。");
  const bytes = new Uint8Array(clear.length + 48);
  bytes.set(header);
  bytes.set(
    new Uint8Array(
      await crypto.subtle.encrypt(
        algorithm(header),
        await key(password, header),
        clear,
      ),
    ),
    32,
  );
  return bytes;
}
export async function unseal(bytes, password) {
  if (
    bytes.length <= 48 ||
    bytes.length > max ||
    magic.some((v, i) => bytes[i] !== v)
  )
    throw Error("无法识别 Daypick 加密文件。");
  const header = bytes.slice(0, 32);
  const secret = await key(password, header);
  let plain;
  try {
    plain = await crypto.subtle.decrypt(
      algorithm(header),
      secret,
      bytes.slice(32),
    );
  } catch {
    throw Error("口令不正确或文件已损坏，未更改数据。");
  }
  const payload = JSON.parse(new TextDecoder().decode(plain));
  if (payload.version !== 1) throw Error("请更新 Daypick 后再读取此文件。");
  return validate(payload.repos);
}

export function to64(bytes) {
  let data = "";
  for (let i = 0; i < bytes.length; i += 16384)
    data += String.fromCharCode(...bytes.subarray(i, i + 16384));
  return btoa(data);
}
export const from64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
export async function digest(repos) {
  return to64(
    new Uint8Array(
      await crypto.subtle.digest("SHA-256", utf8.encode(JSON.stringify(repos))),
    ),
  );
}
export function canPush(base, head) {
  if ((base || "") !== (head || ""))
    throw Error(
      head
        ? "远端已有其他版本。请先拉取并检查本机改动。"
        : "远端同步分支已消失。请检查仓库地址。",
    );
}
