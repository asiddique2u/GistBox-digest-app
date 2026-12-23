"use client";

import { Cloud, CloudOff, LoaderCircle, RefreshCw } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useObservable } from "@/lib/observable";
import { driveSync } from "@/lib/sync";

export function SyncButton() {
  useObservable(driveSync);
  const [open, setOpen] = useState(false);
  const panel = useRef<HTMLDivElement>(null);

  useEffect(() => {
    driveSync.start();
  }, []);
  useEffect(() => {
    if (!open) {
      return;
    }
    const close = (event: MouseEvent) => {
      if (panel.current && !panel.current.contains(event.target as Node)) {
        setOpen(false);
      }
    };
    document.addEventListener("mousedown", close);
    return () => document.removeEventListener("mousedown", close);
  }, [open]);

  if (driveSync.status === "unavailable") {
    return null;
  }
  const syncing = driveSync.status === "syncing";
  return (
    <div className="sync-menu" ref={panel}>
      <button
        aria-expanded={open}
        className="quiet-button"
        onClick={() => setOpen(!open)}
        type="button"
      >
        {syncing ? (
          <LoaderCircle className="spin" size={15} />
        ) : driveSync.isSignedIn ? (
          <Cloud size={15} />
        ) : (
          <CloudOff size={15} />
        )}
        {syncing ? "Syncing…" : driveSync.isSignedIn ? "Synced" : "Sync"}
      </button>
      {open ? (
        <div className="sync-panel" role="dialog" aria-label="Google Drive sync">
          {driveSync.isSignedIn ? (
            <>
              <p className="sync-title">Google Drive sync is on</p>
              <p className="sync-copy">
                Your PDFs, study packs and news groups are kept in a private GistBox folder in your
                Google Drive, and stay in step with the GistBox app on your phone.
              </p>
              {driveSync.lastSynced ? (
                <p className="sync-copy">Last synced {driveSync.lastSynced.toLocaleTimeString()}.</p>
              ) : null}
              {driveSync.error ? <p className="form-error">{driveSync.error}</p> : null}
              <div className="sync-actions">
                <button
                  className="small-button"
                  disabled={syncing}
                  onClick={() => void driveSync.sync()}
                  type="button"
                >
                  <RefreshCw size={14} /> Sync now
                </button>
                <button className="link-button" onClick={() => driveSync.signOut()} type="button">
                  Turn off
                </button>
              </div>
            </>
          ) : (
            <>
              <p className="sync-title">Sync with your phone</p>
              <p className="sync-copy">
                Sign in with Google to keep your PDFs, study packs and news groups in step between
                this website and the GistBox app. They are stored in a private GistBox folder in
                your own Google Drive; GistBox can&apos;t see your other files.
              </p>
              {driveSync.error ? <p className="form-error">{driveSync.error}</p> : null}
              <button className="small-button" onClick={() => void driveSync.signIn()} type="button">
                Sign in with Google
              </button>
            </>
          )}
        </div>
      ) : null}
    </div>
  );
}
