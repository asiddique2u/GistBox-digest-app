import { describe, expect, it } from "vitest";
import { checkPublicUrl, isPublicAddress, UnsafeUrlError } from "./public-address";

describe("downloads only reach the public internet", () => {
  it("refuses private and special addresses", () => {
    for (const address of [
      "127.0.0.1",
      "10.1.2.3",
      "172.16.0.1",
      "192.168.1.1",
      "169.254.169.254",
      "100.64.0.1",
      "0.0.0.0",
      "::1",
      "fd00::1",
      "fe80::1",
      "::ffff:127.0.0.1",
    ]) {
      expect(isPublicAddress(address), address).toBe(false);
    }
    expect(isPublicAddress("8.8.8.8")).toBe(true);
    expect(isPublicAddress("2606:4700:4700::1111")).toBe(true);
  });

  it("refuses unsafe links before connecting", async () => {
    for (const url of [
      "ftp://example.org/",
      "http://127.0.0.1/",
      "http://[::1]/",
      "http://example.org:8080/",
      "https://user:pw@example.org/",
      "not a url",
    ]) {
      await expect(checkPublicUrl(url), url).rejects.toBeInstanceOf(UnsafeUrlError);
    }
  });
});
