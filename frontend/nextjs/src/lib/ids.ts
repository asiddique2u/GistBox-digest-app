/** Ids in the same form the phone makes, so synced items never clash. */
export function newId(): string {
  const micros = BigInt(Date.now()) * BigInt(1000) + BigInt(Math.floor(Math.random() * 1000));
  const random = Math.floor(Math.random() * 2 ** 30);
  return `${micros.toString(36)}-${random.toString(36)}`;
}

export const VALID_ID = /^[a-z0-9-]{1,64}$/;
