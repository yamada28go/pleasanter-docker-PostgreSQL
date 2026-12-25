import assert from "node:assert/strict";
import test from "node:test";
import { mergeServiceJson } from "../scripts/generate-pleasanter-service.mjs";

test("accepts UTF-8 BOMs and keeps image defaults for an empty override", () => {
  assert.deepEqual(
    mergeServiceJson('\uFEFF{"AbsoluteUri":null,"DefaultLanguage":"en"}', "\uFEFF{}"),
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
    mergeServiceJson('{"AbsoluteUri":null,"DefaultLanguage":"ja","RequireHttps":false}', overrides),
    { AbsoluteUri: absoluteUri, DefaultLanguage: "ja", RequireHttps: false },
  );
});

test("merges nested objects and replaces arrays as a whole", () => {
  const defaults = '{"Group":{"Enabled":true,"Limit":3,"Items":["first","second"]}}';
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
  assert.throws(() => mergeServiceJson("{}", '{"Typo":true}'), /Unknown Service\.json key: Typo/);
  assert.throws(
    () => mergeServiceJson('{"Group":{"Enabled":true}}', '{"Group":{"Typo":true}}'),
    /Unknown Service\.json key: Group\.Typo/,
  );
});

test("rejects incompatible overrides, including a non-nullable null", () => {
  const defaults = '{"AbsoluteUri":null,"RequireHttps":false,"Group":{"Items":[]}}';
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

test("requires a confirmed type to replace an otherwise unknown null default", () => {
  assert.throws(
    () => mergeServiceJson('{"NewKey":null}', '{"NewKey":true}'),
    /NewKey: expected null, got boolean/,
  );
});

test("rejects malformed JSON and non-object roots in either input", () => {
  assert.throws(() => mergeServiceJson("{", "{}"), /Image Service\.json is not valid JSON/);
  assert.throws(() => mergeServiceJson("{}", "{"), /Service\.json overrides is not valid JSON/);
  assert.throws(() => mergeServiceJson("null", "{}"), /Image Service\.json must contain a JSON object/);
  assert.throws(() => mergeServiceJson("{}", "[]"), /Service\.json overrides must contain a JSON object/);
});

test("ignores inherited properties when checking known keys", () => {
  assert.throws(
    () => mergeServiceJson("{}", '{"constructor":"override"}'),
    /Unknown Service\.json key: constructor/,
  );
});
