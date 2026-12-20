import { defineConfig } from "vite";

// One HTML file per screen, so there is no router to read or to break.
const pages = ["index", "overview", "mint", "nfts", "redeem", "bonds", "docs"];

export default defineConfig({
  build: { rollupOptions: { input: pages.map((page) => `${page}.html`) } },
});
