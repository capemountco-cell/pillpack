import { createFileRoute } from "@tanstack/react-router";

export const Route = createFileRoute("/")({
  head: () => ({
    meta: [
      { title: "Blank" },
      { name: "description", content: "A clean, blank page." },
      { property: "og:title", content: "Blank" },
      { property: "og:description", content: "A clean, blank page." },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: Index,
});

function Index() {
  return <main aria-label="Blank page" className="min-h-dvh bg-background" />;
}
