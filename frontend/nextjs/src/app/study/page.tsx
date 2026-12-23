import { Suspense } from "react";
import { AppHeader } from "@/components/AppHeader";
import { StudyView } from "./StudyView";

export const metadata = { title: "Study — GistBox" };

export default function StudyPage() {
  return (
    <main className="site-shell">
      <AppHeader />
      <Suspense>
        <StudyView />
      </Suspense>
    </main>
  );
}
