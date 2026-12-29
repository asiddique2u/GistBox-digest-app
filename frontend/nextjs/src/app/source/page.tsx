import { Suspense } from "react";
import { AppHeader } from "@/components/AppHeader";
import { SourceView } from "./SourceView";

export const metadata = { title: "Source page — GistBox" };

export default function SourcePage() {
  return (
    <main className="site-shell">
      <AppHeader />
      <Suspense>
        <SourceView />
      </Suspense>
    </main>
  );
}
