import { describe, expect, it } from "vitest";
import cases from "./__fixtures__/chunker-cases.json";
import { chunkPages, sections } from "./chunker";

// The expected chunks were made by the phone's chunker.dart. Phone and
// website must split text the same way, so synced documents match.
describe("chunker matches the phone", () => {
  for (const [i, testCase] of cases.entries()) {
    it(`case ${i + 1}`, () => {
      expect(chunkPages([testCase.input], 3)).toEqual(testCase.chunks);
      expect(sections(testCase.input, 300)).toEqual(testCase.sections);
    });
  }
});
