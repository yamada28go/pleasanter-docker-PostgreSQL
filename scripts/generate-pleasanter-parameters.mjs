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
    value = JSON.parse(text.replace(/^\uFEFF/, ""));
  } catch {
    throw new Error(`${label} is not valid JSON.`);
  }
  if (value === null || typeof value !== "object") {
    throw new Error(`${label} must contain a JSON object or array.`);
  }
  return value;
}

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
    // A null default alone provides no evidence of the parameter's concrete type.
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

export function generateParameterOverrides(
  projectRoot,
  readDefaults = readImageDefaults,
) {
  const inputDirectory = join(projectRoot, "pleasanter/overrides");
  const outputDirectory = join(projectRoot, "pleasanter/generated");
  const entries = existsSync(inputDirectory)
    ? readdirSync(inputDirectory, { withFileTypes: true })
    : [];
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
  const defaults = names.length ? readDefaults(projectRoot, names) : new Map();
  const merged = names.map((name) => {
    if (!defaults.has(name))
      throw new Error(`Image parameter not found: ${name}`);
    const overrides = readFileSync(join(inputDirectory, name), "utf8");
    return [name, mergeParameterJson(name, defaults.get(name), overrides)];
  });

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
        source: `./${basename(generation)}/${name}`,
        target: `${parametersPath}/${name}`,
        read_only: true,
        bind: { create_host_path: false },
      };
    });
    const manifest = { services: { "parameter-overrides": { volumes } } };
    const temporaryManifest = join(generation, ".compose.json");
    writeFileSync(temporaryManifest, `${JSON.stringify(manifest, null, 2)}\n`);
    // Publish the full mount list only after all files exist. Running containers
    // can still reference the previous generation until they are recreated.
    renameSync(temporaryManifest, join(outputDirectory, "compose.json"));
  } catch (error) {
    rmSync(generation, { recursive: true, force: true });
    throw error;
  }
  return names;
}

export function run() {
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

if (
  process.argv[1] &&
  resolve(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  run();
}
