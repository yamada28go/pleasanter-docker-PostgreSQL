/**
 * Pleasanter Web の設定差分を、Compose で適用できるファイルに変換する。
 *
 * 1. pleasanter/overrides/ にある JSON と同名の既定ファイルを、対象イメージから取得する。
 * 2. 既定値に差分を合成し、完成した JSON を pleasanter/generated/ の配下に保存する。
 * 3. 全ファイルがそろった時点で、docker-compose.parameters.yml が参照する
 *    compose.json を更新し、Web への読み取り専用マウントを定義する。
 */
import { execFileSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { basename, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const parametersPath = "/app/App_Data/Parameters";

// Service.json の直下で、既定値が null でも仕様上の型が分かっている項目。
const nullableServiceTypes = new Map([
  ["AbsoluteUri", "string"],
  ["DeploymentEnvironment", "string"],
  ["EnvironmentName", "string"],
]);

function jsonType(value) {
  if (value === null) return "null";
  if (Array.isArray(value)) return "array";
  return typeof value;
}

function parseCollection(text, label) {
  let value;
  try {
    // イメージの設定ファイルには UTF-8 BOM が付いていることがある。
    value = JSON.parse(text.replace(/^\uFEFF/, ""));
  } catch {
    throw new Error(`${label} is not valid JSON.`);
  }
  if (value === null || typeof value !== "object") {
    throw new Error(`${label} must contain a JSON object or array.`);
  }
  return value;
}

// 差分に挙がったキーだけを処理し、残りはイメージの値を維持する。
// オブジェクトは階層ごとに合成し、配列は型を照合したうえで全体を置き換える。
function mergeObject(name, defaults, overrides, path = "") {
  const changes = Object.entries(overrides).map(([key, value]) => {
    const property = path ? `${path}.${key}` : key;
    if (!Object.hasOwn(defaults, key)) {
      throw new Error(`Unknown ${name} key: ${property}`);
    }

    const defaultValue = defaults[key];
    const defaultType = jsonType(defaultValue);
    const overrideType = jsonType(value);
    if (defaultType === "object" && overrideType === "object") {
      return [key, mergeObject(name, defaultValue, value, property)];
    }

    const nullableType =
      !path && name === "Service.json"
        ? nullableServiceTypes.get(key)
        : undefined;
    // 既定値が null で仕様上の型も分からない項目は、差分の値を型の照合なしで受け入れる。
    const expectedType = defaultType === "null" ? nullableType : defaultType;
    const acceptsNull = defaultType === "null" || nullableType === defaultType;
    if (
      expectedType &&
      overrideType !== expectedType &&
      !(overrideType === "null" && acceptsNull)
    ) {
      throw new Error(
        `Incompatible ${name} type at ${property}: expected ${expectedType}, got ${overrideType}.`,
      );
    }
    return [key, value];
  });
  return { ...defaults, ...Object.fromEntries(changes) };
}

// 1 ファイル分の合成。ルートが配列の場合も、配列全体を差分の値で置き換える。
export function mergeParameterJson(name, defaultsText, overridesText) {
  const defaults = parseCollection(defaultsText, `Image ${name}`);
  const overrides = parseCollection(overridesText, `${name} overrides`);
  if (jsonType(defaults) !== jsonType(overrides)) {
    throw new Error(
      `${name} overrides must have the same JSON root type as the image file.`,
    );
  }
  return Array.isArray(defaults)
    ? overrides
    : mergeObject(name, defaults, overrides);
}

function docker(projectRoot, ...args) {
  return execFileSync("docker", args, {
    cwd: projectRoot,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "inherit"],
  });
}

function readImageDefaults(projectRoot, names) {
  // 基本の Compose 定義から pleasanter-web のイメージ名を解決する。
  // 設定の追加定義やサービスの env_file の読み込みは、イメージ名の取得には不要。
  const config = JSON.parse(
    docker(
      projectRoot,
      "compose",
      "-f",
      "docker-compose.yml",
      "config",
      "--no-env-resolution",
      "--format",
      "json",
      "pleasanter-web",
    ),
  );
  const image = config.services["pleasanter-web"].image;
  const temporaryDirectory = mkdtempSync(
    join(projectRoot, "pleasanter/generated/.defaults-"),
  );
  try {
    // 取得済みイメージからファイルをコピーするための一時コンテナを作る。
    // コンテナは起動せず、コピー後に一時ディレクトリとともに片付ける。
    const container = docker(
      projectRoot,
      "container",
      "create",
      "--pull=never",
      "--network=none",
      image,
    ).trim();
    try {
      return new Map(
        names.map((name) => {
          const defaultsPath = join(temporaryDirectory, name);
          try {
            docker(
              projectRoot,
              "container",
              "cp",
              "-L",
              `${container}:${parametersPath}/${name}`,
              relative(projectRoot, defaultsPath),
            );
          } catch {
            throw new Error(
              `Could not copy ${name} from ${parametersPath} in ${image}.`,
            );
          }
          return [name, readFileSync(defaultsPath, "utf8")];
        }),
      );
    } finally {
      docker(projectRoot, "container", "rm", "-v", container);
    }
  } finally {
    rmSync(temporaryDirectory, { recursive: true, force: true });
  }
}

// readDefaults を差し替えると、テストでは Docker を使わずに生成結果を検証できる。
export function generateParameterOverrides(
  projectRoot,
  readDefaults = readImageDefaults,
) {
  const inputDirectory = join(projectRoot, "pleasanter/overrides");
  const outputDirectory = join(projectRoot, "pleasanter/generated");
  const entries = existsSync(inputDirectory)
    ? readdirSync(inputDirectory, { withFileTypes: true })
    : [];
  // 直下の通常ファイルを対象とし、マウント元パスに使うファイル名の文字を制限する。
  const names = entries
    .filter((entry) => entry.name.endsWith(".json"))
    .map((entry) => {
      if (
        !entry.isFile() ||
        !/^[A-Za-z0-9][A-Za-z0-9_.-]*\.json$/.test(entry.name)
      ) {
        throw new Error(`Invalid parameter override file: ${entry.name}`);
      }
      return entry.name;
    })
    .sort();

  mkdirSync(outputDirectory, { recursive: true });
  // 差分が空なら Docker にアクセスせず、後続の処理で空のマウント定義を生成する。
  const defaults = names.length ? readDefaults(projectRoot, names) : new Map();

  // 全ファイルを先に検証し、途中でエラーがあれば前回の生成結果をそのまま使えるようにする。
  const merged = names.map((name) => {
    if (!defaults.has(name))
      throw new Error(`Image parameter not found: ${name}`);
    const overrides = readFileSync(join(inputDirectory, name), "utf8");
    return [name, mergeParameterJson(name, defaults.get(name), overrides)];
  });

  // 既に稼働中のコンテナが参照するファイルを残し、今回の出力は別のディレクトリに置く。
  const generation = mkdtempSync(join(outputDirectory, "parameters-"));
  try {
    const volumes = merged.map(([name, value]) => {
      writeFileSync(
        join(generation, name),
        `${JSON.stringify(value, null, 2)}\n`,
        { mode: 0o644 },
      );
      return {
        type: "bind",
        // extends で読み込む compose.json と同じディレクトリを基準にする。
        source: `./${basename(generation)}/${name}`,
        target: `${parametersPath}/${name}`,
        read_only: true,
        bind: { create_host_path: false },
      };
    });
    const manifest = { services: { "parameter-overrides": { volumes } } };
    const temporaryManifest = join(generation, ".compose.json");
    writeFileSync(temporaryManifest, `${JSON.stringify(manifest, null, 2)}\n`);
    // 出力がすべてそろってから、Compose が参照するマウント定義を切り替える。
    renameSync(temporaryManifest, join(outputDirectory, "compose.json"));
  } catch (error) {
    rmSync(generation, { recursive: true, force: true });
    throw error;
  }
  return names;
}

function run() {
  try {
    const names = generateParameterOverrides(root);
    const description = names.length
      ? names.join(", ")
      : "no parameter overrides";
    console.log(
      `Generated pleasanter/generated/compose.json (${description}).`,
    );
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}

// CLI として直接実行された場合に生成する。テストなどからの import 時は関数だけを提供する。
if (
  process.argv[1] &&
  resolve(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  run();
}
