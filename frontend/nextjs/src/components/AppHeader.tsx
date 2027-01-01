"use client";

import { BookOpen } from "lucide-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { ServiceQuality } from "./ServiceQuality";
import { SyncButton } from "./SyncButton";

const TABS = [
  { href: "/", label: "Digest" },
  { href: "/news", label: "News" },
  { href: "/ask", label: "Ask" },
  { href: "/study", label: "Study" },
];

export function AppHeader() {
  const pathname = usePathname();
  return (
    <header className="topbar app-topbar">
      <Link className="brand" href="/" aria-label="GistBox home">
        <span className="brand-mark">
          <BookOpen size={19} strokeWidth={2.2} />
        </span>
        <span className="brand-name">
          gist<span>box</span>
        </span>
      </Link>
      <nav className="app-tabs" aria-label="Main navigation">
        {TABS.map((tab) => {
          const active = tab.href === "/" ? pathname === "/" : pathname.startsWith(tab.href);
          return (
            <Link
              aria-current={active ? "page" : undefined}
              className={active ? "app-tab app-tab-active" : "app-tab"}
              href={tab.href}
              key={tab.href}
            >
              {tab.label}
            </Link>
          );
        })}
      </nav>
      <ServiceQuality />
      <SyncButton />
    </header>
  );
}
