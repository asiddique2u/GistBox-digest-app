import { Suspense } from "react";
import { AppHeader } from "@/components/AppHeader";
import { AskView } from "./AskView";

export const metadata = { title: "Ask your PDFs — GistBox" };

export default function AskPage() {
  return (
    <main className="site-shell">
      <AppHeader />
      <Suspense>
        <AskView />
      </Suspense>
    </main>
  );
}
