import { useSyncExternalStore } from "react";

/** A value that tells React when it changed. */
export class Observable {
  private listeners = new Set<() => void>();
  version = 0;

  subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  };

  getVersion = (): number => this.version;

  protected notify(): void {
    this.version++;
    this.listeners.forEach((listener) => listener());
  }
}

export function useObservable(value: Observable): number {
  return useSyncExternalStore(value.subscribe, value.getVersion, () => 0);
}
