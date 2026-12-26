import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { mergeParameterJson, run } from "./generate-pleasanter-parameters.mjs";

export function mergeServiceJson(defaults, overrides) {
  return mergeParameterJson("Service.json", defaults, overrides);
}

if (
  process.argv[1] &&
  resolve(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  run();
}
