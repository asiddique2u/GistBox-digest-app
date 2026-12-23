/** The GistBox server's address, for the website's own server routes. */
export function backendUrl(path: string): URL | null {
  const base =
    process.env.DIGEST_API_URL ??
    (process.env.NODE_ENV === "production" ? null : "http://127.0.0.1:8000");
  if (!base) {
    return null;
  }
  try {
    return new URL(path, base);
  } catch {
    return null;
  }
}
