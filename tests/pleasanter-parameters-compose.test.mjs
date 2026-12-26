/**
 * 生成した Pleasanter の設定を Compose に適用できるか検証する構成テスト。
 * テスト用 JSON を合成し、Docker Compose CLI で構成を展開する。
 * 基本構成・HTTPS-PORTAL・Cloudflare Tunnel で対象ファイルが読み取り専用になり、
 * 差分ファイルを外すとマウントが消えることを確認する。
 */
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, normalize } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { generateParameterOverrides } from "../scripts/generate-pleasanter-parameters.mjs";

const root = fileURLToPath(new URL("../", import.meta.url));
const base = ["-f", "docker-compose.yml"];
const overlay = ["-f", "docker-compose.parameters.yml"];

function render(project, files) {
  const config = execFileSync(
    "docker",
    ["compose", ...files, "config", "--no-env-resolution", "--format", "json"],
    { cwd: project, encoding: "utf8" },
  );
  return JSON.parse(config);
}

test("Compose mounts the generated files read-only with either HTTPS overlay", (context) => {
  const project = mkdtempSync(join(tmpdir(), "pleasanter-parameter-compose-"));
  context.after(() => rmSync(project, { recursive: true, force: true }));
  for (const file of [
    "docker-compose.yml",
    "docker-compose.parameters.yml",
    "docker-compose.cloudflare-tunnel.yml",
    "docker-compose.https-portal.yml",
  ]) {
    copyFileSync(join(root, file), join(project, file));
  }
  copyFileSync(join(root, ".env.example"), join(project, ".env"));
  copyFileSync(
    join(root, ".env.secrets.example"),
    join(project, ".env.secrets"),
  );

  const input = join(project, "pleasanter/overrides");
  mkdirSync(input, { recursive: true });
  writeFileSync(
    join(input, "Service.json"),
    '{"AbsoluteUri":"https://pleasanter.example.com"}',
  );
  writeFileSync(join(input, "BackgroundService.json"), '{"Reminder":true}');
  generateParameterOverrides(
    project,
    () =>
      new Map([
        ["Service.json", '{"AbsoluteUri":null}'],
        ["BackgroundService.json", '{"Reminder":false}'],
      ]),
  );

  const files = [...base, ...overlay];
  for (const https of [
    [],
    ["-f", "docker-compose.https-portal.yml"],
    ["-f", "docker-compose.cloudflare-tunnel.yml"],
  ]) {
    const config = render(project, [...files, ...https]);
    const mounts = config.services["pleasanter-web"].volumes;
    assert.deepEqual(mounts.map((mount) => mount.target).sort(), [
      "/app/App_Data/Parameters/BackgroundService.json",
      "/app/App_Data/Parameters/Service.json",
    ]);
    for (const mount of mounts) {
      assert.equal(mount.type, "bind");
      assert.equal(mount.read_only, true);
      assert.equal(mount.bind.create_host_path, false);
      assert.ok(
        normalize(mount.source).startsWith(
          join(project, "pleasanter/generated/parameters-"),
        ),
      );
    }
  }

  rmSync(join(input, "Service.json"));
  rmSync(join(input, "BackgroundService.json"));
  generateParameterOverrides(project);
  assert.deepEqual(
    render(project, files).services["pleasanter-web"].volumes ?? [],
    [],
  );
});
