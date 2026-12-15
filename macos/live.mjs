// Developer-only SwiftUI host. No hot loader is linked into the shipping app.
import { spawn, execFile, execFileSync } from "node:child_process";
import {
  copyFileSync,
  existsSync,
  watch,
  mkdtempSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
  renameSync,
  rmSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

process.chdir(fileURLToPath(new URL("../", import.meta.url)));
const run = promisify(execFile);
const temp = mkdtempSync(join(tmpdir(), "daypick-live-"));
const app = join(temp, "Daypick Live.app", "Contents");
const bin = join(app, "MacOS");
const libs = join(app, "Frameworks");
const resources = join(app, "Resources");
for (const d of [bin, libs, resources]) mkdirSync(d, { recursive: true });
const sdk = [
  "-swift-version",
  "5",
  "-target",
  process.arch + "-apple-macos14.0",
  "-parse-as-library",
  "-j",
  "6",
];
const link = [
  "-I",
  temp,
  "-L",
  libs,
  "-lDaypickCore",
  "-Xlinker",
  "-rpath",
  "-Xlinker",
  "@executable_path/../Frameworks",
];
const swift = (args) =>
  run("xcrun", ["swiftc", ...sdk, ...args], { maxBuffer: 4194304 });
const views = () =>
  readdirSync("macos/Native")
    .filter(
      (f) =>
        f.endsWith(".swift") && !["Store.swift", "Vault.swift", "RepositorySync.swift", "RepositoryPeople.swift"].includes(f),
    )
    .map((f) => "macos/Native/" + f);
function source(file) {
  const dest = join(temp, file.split("/").at(-1));
  writeFileSync(
    dest,
    '@testable import DaypickCore\n#sourceLocation(file: "' +
      file +
      '", line: 1)\n' +
      readFileSync(file, "utf8") +
      "\n",
  );
  return dest;
}
async function host() {
  const icon = "dist/macos/Daypick.app/Contents/Resources/Daypick.icns";
  if (existsSync(icon)) copyFileSync(icon, join(resources, "Daypick.icns"));
  const plist = readFileSync("macos/Info.plist", "utf8")
    .replace("app.daypick.desktop", "app.daypick.live")
    .replaceAll(">Daypick<", ">Daypick Live<");
  writeFileSync(join(app, "Info.plist"), plist);
  execFileSync("node_modules/.bin/esbuild", [
    "macos/Storage.js",
    "--bundle",
    "--format=iife",
    "--global-name=Domain",
    "--target=safari17",
    "--outfile=" + join(resources, "Domain.js"),
  ]);
  await swift([
    "-emit-library",
    "-emit-module",
    "-enable-testing",
    "-module-name",
    "DaypickCore",
    "-emit-module-path",
    join(temp, "DaypickCore.swiftmodule"),
    "-Xlinker",
    "-install_name",
    "-Xlinker",
    "@rpath/libDaypickCore.dylib",
    "macos/Live/Contract.swift",
    "macos/Native/Store.swift",
    "macos/Native/Vault.swift",
    "macos/Native/RepositorySync.swift",
    "macos/Native/RepositoryPeople.swift",
    ...readdirSync("macos/Core").filter((f) => f.endsWith(".swift")).map((f) => "macos/Core/" + f),
    ...readdirSync("macos/Updates").filter((f) => f.endsWith(".swift")).map((f) => "macos/Updates/" + f),
    "macos/WorkspaceStorage.swift",
    "macos/Git.swift",
    "-o",
    join(libs, "libDaypickCore.dylib"),
  ]);
  await swift([
    ...link,
    "-D",
    "DAYPICK_LIVE",
    source("macos/main.swift"),
    "macos/Live/Host.swift",
    "-o",
    join(bin, "Daypick Live"),
  ]);
  execFileSync("codesign", [
    "--force",
    "--sign",
    "-",
    join(temp, "Daypick Live.app"),
  ]);
}
let building = false,
  dirty = false,
  generation = 0,
  debounce,
  done = false;
async function refresh() {
  if (building) {
    dirty = true;
    return;
  }
  building = true;
  const start = Date.now();
  const module = "DaypickViews" + ++generation;
  try {
    await swift([
      ...link,
      "-emit-library",
      "-module-name",
      module,
      ...[...views(), "macos/Live/Factory.swift"].map(source),
      "-o",
      join(temp, module + ".dylib"),
    ]);
    if (!dirty && !done) {
      writeFileSync(join(temp, "next"), String(generation));
      renameSync(join(temp, "next"), join(temp, "ready"));
      console.log(
        "界面编译 #" +
          generation +
          " · " +
          ((Date.now() - start) / 1000).toFixed(1) +
          "s",
      );
    }
  } catch (e) {
    console.error(e.stderr || e.message);
    console.warn("保留上次预览，修正并保存后自动重试。");
  } finally {
    building = false;
    if (dirty && !done) {
      dirty = false;
      refresh();
    } else if (done) cleanup();
  }
}
function cleanup() {
  rmSync(temp, { recursive: true, force: true });
}
console.log("正在启动 Daypick Live，使用独立预览工作区…");
try {
  await host();
} catch (e) {
  console.error(e.stderr || e.message);
  cleanup();
  process.exit(1);
}
const client = spawn(join(bin, "Daypick Live"), [], { stdio: "inherit" });
const coreWatcher = watch("macos/Core", () => console.warn("核心逻辑有变更，请重启预览。"));
const watcher = watch("macos/Native", (_, file) => {
  if (!file?.endsWith(".swift")) return;
  if (["Store.swift", "Vault.swift", "RepositorySync.swift", "RepositoryPeople.swift"].includes(file)) {
    console.warn("核心逻辑有变更，请重启预览。");
    return;
  }
  clearTimeout(debounce);
  debounce = setTimeout(refresh, 250);
});
client.on("exit", (code) => {
  done = true;
  clearTimeout(debounce);
  watcher.close();
  coreWatcher.close();
  if (!building) cleanup();
  process.exitCode = code ?? 0;
});
process.on("SIGINT", () => client.kill());
process.on("SIGTERM", () => client.kill());
refresh();
