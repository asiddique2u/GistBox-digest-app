import { Suspense } from "react";
import { AppHeader } from "@/components/AppHeader";
import { NewsView } from "./NewsView";

export const metadata = { title: "News groups — GistBox" };

export default function NewsPage() {
  return (
    <main className="site-shell">
      <AppHeader />
      <Suspense>
        <NewsView />
      </Suspense>
    </main>
  );
}
