import { execFileSync } from "node:child_process";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const servicePath = "/app/App_Data/Parameters/Service.json";
const nullableTypes = new Map([
  ["AbsoluteUri", "string"],
  ["DeploymentEnvironment", "string"],
  ["EnvironmentName", "string"],
]);

function jsonType(value) {
  if (value === null) return "null";
  if (Array.isArray(value)) return "array";
  return typeof value;
}

function parseObject(text, label) {
  let value;
  try {
    value = JSON.parse(text.replace(/^\uFEFF/, ""));
  } catch {
    throw new Error(`${label} is not valid JSON.`);
  }
  if (jsonType(value) !== "object") {
    throw new Error(`${label} must contain a JSON object.`);
  }
  return value;
}

function mergeObject(defaults, overrides, path = "") {
  const changes = Object.entries(overrides).map(([key, value]) => {
    const property = path ? `${path}.${key}` : key;
    if (!Object.hasOwn(defaults, key)) {
      throw new Error(`Unknown Service.json key: ${property}`);
    }

    const defaultValue = defaults[key];
    const defaultType = jsonType(defaultValue);
    const overrideType = jsonType(value);
    if (defaultType === "object" && overrideType === "object") {
      return [key, mergeObject(defaultValue, value, property)];
    }

    const nullableType = path ? undefined : nullableTypes.get(key);
    const expectedType =
      defaultType === "null" && nullableType ? nullableType : defaultType;
    const acceptsNull = defaultType === "null" || nullableType === defaultType;
    if (
      overrideType !== expectedType &&
      !(overrideType === "null" && acceptsNull)
    ) {
      throw new Error(
        `Incompatible Service.json type at ${property}: expected ${expectedType}, got ${overrideType}.`,
      );
    }
    return [key, value];
  });
  return { ...defaults, ...Object.fromEntries(changes) };
}

export function mergeServiceJson(defaultsText, overridesText) {
  return mergeObject(
    parseObject(defaultsText, "Image Service.json"),
    parseObject(overridesText, "Service.json overrides"),
  );
}

function docker(...args) {
  return execFileSync("docker", args, {
    cwd: root,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "inherit"],
  });
}

function generateServiceJson() {
  const overrides = readFileSync(
    join(root, "pleasanter/overrides/Service.json"),
    "utf8",
  );
  const config = JSON.parse(
    docker(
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
  const outputDirectory = join(root, "pleasanter/generated");
  mkdirSync(outputDirectory, { recursive: true });
  const temporaryDirectory = mkdtempSync(join(outputDirectory, ".service-"));

  try {
    const defaultsPath = join(temporaryDirectory, "defaults.json");
    const container = docker(
      "container",
      "create",
      "--pull=never",
      "--network=none",
      image,
    ).trim();
    try {
      docker(
        "container",
        "cp",
        "-L",
        `${container}:${servicePath}`,
        relative(root, defaultsPath),
      );
    } finally {
      docker("container", "rm", "-v", container);
    }

    const merged = mergeServiceJson(readFileSync(defaultsPath, "utf8"), overrides);
    const temporaryOutput = join(temporaryDirectory, "Service.json");
    writeFileSync(temporaryOutput, `${JSON.stringify(merged, null, 2)}\n`, { mode: 0o644 });
    renameSync(temporaryOutput, join(outputDirectory, "Service.json"));
    console.log(`Generated pleasanter/generated/Service.json from ${image}.`);
  } finally {
    rmSync(temporaryDirectory, { recursive: true, force: true });
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    generateServiceJson();
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
