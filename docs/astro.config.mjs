import { defineConfig } from "astro/config";
import zuedocs from "zuedocs/astro";

// No `site` yet: the docs domain is not decided. ZueDocs falls back to the
// Vercel production URL for canonical links and preview images when deployed.
export default defineConfig({
  output: "static",
  integrations: [zuedocs()],
  devToolbar: { enabled: false },
  vite: {
    build: {
      // ZueDocs lazy-loads Mermaid only for diagram pages. Mermaid's generated
      // parser is a single ~650 kB module, so it cannot be split further.
      chunkSizeWarningLimit: 700
    }
  }
});
