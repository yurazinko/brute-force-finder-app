const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const { describe, test } = require("node:test")
const Module = require("node:module")
const ts = require("typescript")

const sourcePath = path.resolve(
  __dirname,
  "../../../../../app/javascript/components/path_builder/utils/patternUtils.ts",
)
const compiled = ts.transpileModule(fs.readFileSync(sourcePath, "utf8"), {
  compilerOptions: {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2022,
  },
}).outputText
const utilityModule = new Module(sourcePath, module)
utilityModule.filename = sourcePath
utilityModule.paths = Module._nodeModulePaths(path.dirname(sourcePath))
utilityModule._compile(compiled, sourcePath)

const {
  appendPatternSegment,
  describePattern,
  normalizePatternSegments,
  parsePatternSegments,
  parseSegmentInput,
  serializePatternSegments,
} = utilityModule.exports

describe("Path Builder pattern utilities", () => {
  test("round-trips single and deep segment wildcards", () => {
    for (const pattern of ["/issues/*", "/issues/**", "/**/jobs/**"]) {
      assert.equal(serializePatternSegments(parsePatternSegments(pattern)), pattern)
    }
  })

  test("distinguishes a segment prefix from a trailing path remainder", () => {
    assert.deepEqual(parsePatternSegments("/locale*/jobs"), [
      { mode: "prefix_wildcard", value: "locale" },
      { mode: "exact", value: "jobs" },
    ])
    assert.deepEqual(parsePatternSegments("/remote/jobs*"), [
      { mode: "exact", value: "remote" },
      { mode: "suffix_wildcard", value: "jobs" },
    ])
    assert.deepEqual(parseSegmentInput("jobs*", false), {
      mode: "prefix_wildcard",
      value: "jobs",
    })
    assert.deepEqual(parseSegmentInput("jobs*", true), {
      mode: "suffix_wildcard",
      value: "jobs",
    })
  })

  test("converts a trailing remainder wildcard to a segment prefix when a segment is appended", () => {
    assert.deepEqual(appendPatternSegment([
      { mode: "exact", value: "remote" },
      { mode: "suffix_wildcard", value: "jobs" },
    ]), [
      { mode: "exact", value: "remote" },
      { mode: "prefix_wildcard", value: "jobs" },
      { mode: "exact", value: "new" },
    ])
  })

  test("moves wildcard modes when a segment becomes or stops being terminal", () => {
    assert.deepEqual(normalizePatternSegments([
      { mode: "prefix_wildcard", value: "jobs" },
    ]), [
      { mode: "suffix_wildcard", value: "jobs" },
    ])
    assert.deepEqual(normalizePatternSegments([
      { mode: "suffix_wildcard", value: "jobs" },
      { mode: "exact", value: "details" },
    ]), [
      { mode: "prefix_wildcard", value: "jobs" },
      { mode: "exact", value: "details" },
    ])
  })

  test("preserves the meaning of consecutive single-segment wildcards", () => {
    const pattern = [
      { mode: "exact", value: "issues" },
      { mode: "folder_wildcard", value: "" },
      { mode: "folder_wildcard", value: "" },
    ]

    assert.equal(serializePatternSegments(pattern), "/issues/*/*")
  })

  test("explains matching rules in plain language without technical terminology", () => {
    assert.match(describePattern("/jobs/*"), /One page directly below it, not deeper pages/)
    assert.match(describePattern("/jobs/**"), /matches the page itself and everything below it/)
    assert.match(describePattern("/locale*/jobs"), /name must start with "locale"/)
    assert.match(describePattern("/remote/jobs*"), /address must start with "\/remote\/jobs"/)
    assert.doesNotMatch(describePattern("/remote/jobs*"), /segment|prefix|wildcard/i)
  })

  test("normalizes trailing slashes while parsing an existing pattern", () => {
    assert.equal(serializePatternSegments(parsePatternSegments("/jobs/**/")), "/jobs/**")
  })
})
