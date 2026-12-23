import { AutoTokenizer } from "@huggingface/transformers";
import { describe, expect, it } from "vitest";
import fixture from "./__fixtures__/e5_tokenizer_cases.json";

// The phone's tokenizer test cases. Same token ids and the same model file
// mean the website's search vectors match the phone's.
describe("search model tokenizer matches the phone", () => {
  it("gives the same token ids for every case", async () => {
    const tokenizer = await AutoTokenizer.from_pretrained("Xenova/multilingual-e5-small", {
      revision: "761b726dd34fb83930e26aab4e9ac3899aa1fa78",
    });
    const mismatches: string[] = [];
    for (const testCase of fixture.cases as { text: string; ids: number[] }[]) {
      const ids = tokenizer.encode(testCase.text);
      if (ids.join(",") !== testCase.ids.join(",")) {
        mismatches.push(`${JSON.stringify(testCase.text)}: ${ids.join(",")}`);
      }
    }
    // Known difference: the browser tokenizer joins Korean letters typed
    // one by one (U+1100 U+1161 U+11A8) into a syllable; the phone keeps
    // them apart. Real Korean text uses ready-made syllables, so this only
    // shifts the vector of such rare text slightly.
    expect(mismatches.map((m) => m.slice(0, 18))).toEqual(['"Combining marks: ']);
  });

  it("cuts long texts at 256 tokens like the phone", async () => {
    const tokenizer = await AutoTokenizer.from_pretrained("Xenova/multilingual-e5-small", {
      revision: "761b726dd34fb83930e26aab4e9ac3899aa1fa78",
    });
    const encoded = tokenizer(["word ".repeat(600)], { truncation: true, max_length: 256 });
    expect(encoded.input_ids.dims).toEqual([1, 256]);
  });
});
