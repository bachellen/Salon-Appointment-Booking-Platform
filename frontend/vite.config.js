import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  // Local development only: forward /api to Django so the browser sees one origin,
  // exactly like CloudFront does in AWS.
  server: { proxy: { "/api": "http://localhost:8000" } },
});
