/**
 * generate-pleasanter-parameters.mjs の単体テスト。
 * 既定値をテスト用 JSON に置き換え、Node.js のテストランナーで実行する。
 * 合成規則、入力エラー、複数ファイルの生成、失敗時に前回の結果が残ることを確認する。
 */
import assert from "node:assert/strict";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import {
  generateParameterOverrides,
  mergeParameterJson,
} from "../scripts/generate-pleasanter-parameters.mjs";

function mergeServiceJson(defaults, overrides) {
  return mergeParameterJson("Service.json", defaults, overrides);
}

test("accepts UTF-8 BOMs and keeps image defaults for an empty override", () => {
  assert.deepEqual(
    mergeServiceJson(
      '\uFEFF{"AbsoluteUri":null,"DefaultLanguage":"en"}',
      "\uFEFF{}",
    ),
    { AbsoluteUri: null, DefaultLanguage: "en" },
  );
});

test("applies the same override to each version's defaults", () => {
  const overrides = '{"AbsoluteUri":"https://pleasanter.example.com"}';
  const absoluteUri = "https://pleasanter.example.com";

  assert.deepEqual(
    mergeServiceJson('{"AbsoluteUri":null,"DefaultLanguage":"en"}', overrides),
    { AbsoluteUri: absoluteUri, DefaultLanguage: "en" },
  );
  assert.deepEqual(
    mergeServiceJson(
      '{"AbsoluteUri":null,"DefaultLanguage":"ja","RequireHttps":false}',
      overrides,
    ),
    { AbsoluteUri: absoluteUri, DefaultLanguage: "ja", RequireHttps: false },
  );
});

test("merges nested objects and replaces arrays as a whole", () => {
  const defaults =
    '{"Group":{"Enabled":true,"Limit":3,"Items":["first","second"]}}';
  const overrides = '{"Group":{"Enabled":false,"Items":["replacement"]}}';

  assert.deepEqual(mergeServiceJson(defaults, overrides), {
    Group: { Enabled: false, Limit: 3, Items: ["replacement"] },
  });
  assert.deepEqual(mergeServiceJson(defaults, '{"Group":{"Items":[]}}'), {
    Group: { Enabled: true, Limit: 3, Items: [] },
  });
});

test("accepts explicit null for a documented nullable field", () => {
  const defaults = '{"AbsoluteUri":"https://pleasanter.example.com"}';
  assert.deepEqual(mergeServiceJson(defaults, '{"AbsoluteUri":null}'), {
    AbsoluteUri: null,
  });
});

test("rejects unknown keys at the top level and inside objects", () => {
  assert.throws(
    () => mergeServiceJson("{}", '{"Typo":true}'),
    /Unknown Service\.json key: Typo/,
  );
  assert.throws(
    () =>
      mergeServiceJson('{"Group":{"Enabled":true}}', '{"Group":{"Typo":true}}'),
    /Unknown Service\.json key: Group\.Typo/,
  );
});

test("rejects incompatible overrides, including a non-nullable null", () => {
  const defaults =
    '{"AbsoluteUri":null,"RequireHttps":false,"Group":{"Items":[]}}';
  assert.throws(
    () => mergeServiceJson(defaults, '{"AbsoluteUri":false}'),
    /AbsoluteUri: expected string, got boolean/,
  );
  assert.throws(
    () => mergeServiceJson(defaults, '{"RequireHttps":null}'),
    /RequireHttps: expected boolean, got null/,
  );
  assert.throws(
    () => mergeServiceJson(defaults, '{"Group":{"Items":{}}}'),
    /Group\.Items: expected array, got object/,
  );
});

test("allows overriding a null default when its concrete type cannot be inferred", () => {
  assert.deepEqual(
    mergeParameterJson("Example.json", '{"NewKey":null}', '{"NewKey":true}'),
    { NewKey: true },
  );
});

test("replaces a root array as a whole", () => {
  assert.deepEqual(
    mergeParameterJson("Example.json", '[{"A":1}]', '[{"B":2}]'),
    [{ B: 2 }],
  );
});

test("rejects malformed JSON and incompatible roots in either input", () => {
  assert.throws(
    () => mergeServiceJson("{", "{}"),
    /Image Service\.json is not valid JSON/,
  );
  assert.throws(
    () => mergeServiceJson("{}", "{"),
    /Service\.json overrides is not valid JSON/,
  );
  assert.throws(
    () => mergeServiceJson("null", "{}"),
    /Image Service\.json must contain a JSON object or array/,
  );
  assert.throws(
    () => mergeServiceJson("{}", "[]"),
    /Service\.json overrides must have the same JSON root type/,
  );
});

test("ignores inherited properties when checking known keys", () => {
  assert.throws(
    () => mergeServiceJson("{}", '{"constructor":"override"}'),
    /Unknown Service\.json key: constructor/,
  );
});

test("publishes multiple files together and retains the previous mount list on failure", (context) => {
  const project = mkdtempSync(join(tmpdir(), "pleasanter-parameters-"));
  context.after(() => rmSync(project, { recursive: true, force: true }));
  const input = join(project, "pleasanter/overrides");
  const output = join(project, "pleasanter/generated");
  mkdirSync(input, { recursive: true });
  writeFileSync(
    join(input, "Service.json"),
    '{"AbsoluteUri":"https://pleasanter.example.com"}',
  );
  writeFileSync(join(input, "BackgroundService.json"), '{"Reminder":true}');
  const defaults = new Map([
    ["Service.json", '{"AbsoluteUri":null,"DefaultLanguage":"en"}'],
    ["BackgroundService.json", '{"Reminder":false,"DeleteSysLog":false}'],
    ["Mail.json", '{"SmtpPort":25}'],
  ]);
  const expectedNames = ["BackgroundService.json", "Service.json"];
  assert.deepEqual(
    generateParameterOverrides(project, (_project, names) => {
      assert.deepEqual(names, expectedNames);
      return defaults;
    }),
    expectedNames,
  );

  const manifestPath = join(output, "compose.json");
  const manifest = readFileSync(manifestPath, "utf8");
  const mounts = JSON.parse(manifest).services["parameter-overrides"].volumes;
  assert.deepEqual(
    mounts.map((mount) => mount.target),
    expectedNames.map((name) => `/app/App_Data/Parameters/${name}`),
  );
  assert.deepEqual(
    JSON.parse(readFileSync(join(output, mounts[0].source), "utf8")),
    { Reminder: true, DeleteSysLog: false },
  );
  const originalService = readFileSync(join(output, mounts[1].source), "utf8");
  assert.deepEqual(JSON.parse(originalService), {
    AbsoluteUri: "https://pleasanter.example.com",
    DefaultLanguage: "en",
  });

  writeFileSync(join(input, "Unknown.json"), "{}");
  assert.throws(
    () => generateParameterOverrides(project, () => defaults),
    /Image parameter not found: Unknown\.json/,
  );
  assert.equal(readFileSync(manifestPath, "utf8"), manifest);
  rmSync(join(input, "Unknown.json"));

  writeFileSync(
    join(input, "Service.json"),
    '{"AbsoluteUri":"https://updated.example.com"}',
  );
  writeFileSync(join(input, "BackgroundService.json"), '{"Reminder":"true"}');
  assert.throws(
    () => generateParameterOverrides(project, () => defaults),
    /Incompatible BackgroundService\.json type/,
  );
  assert.equal(readFileSync(manifestPath, "utf8"), manifest);

  rmSync(join(input, "BackgroundService.json"));
  generateParameterOverrides(project, () => defaults);
  const updatedMounts = JSON.parse(readFileSync(manifestPath, "utf8")).services[
    "parameter-overrides"
  ].volumes;
  assert.deepEqual(
    updatedMounts.map((mount) => mount.target),
    ["/app/App_Data/Parameters/Service.json"],
  );
  assert.notEqual(updatedMounts[0].source, mounts[1].source);
  assert.equal(
    readFileSync(join(output, mounts[1].source), "utf8"),
    originalService,
  );
});

test("publishes an empty mount list without loading an image when there are no overrides", (context) => {
  const project = mkdtempSync(join(tmpdir(), "pleasanter-parameters-"));
  context.after(() => rmSync(project, { recursive: true, force: true }));
  assert.deepEqual(
    generateParameterOverrides(project, () => assert.fail("No image needed")),
    [],
  );
  const manifest = JSON.parse(
    readFileSync(join(project, "pleasanter/generated/compose.json"), "utf8"),
  );
  assert.deepEqual(manifest.services["parameter-overrides"].volumes, []);
});
