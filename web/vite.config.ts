import { defineConfig } from "vite";

export default defineConfig({
  base: "/wig/",
  build: {
    outDir: "dist",
    emptyOutDir: true,
  },
});
