import { defineConfig } from "@playwright/test";

// E2E 跑在独立验证实例(默认 8089),不触碰用户数据。
// 浏览器二进制在项目 .tools/ms-playwright(PLAYWRIGHT_BROWSERS_PATH)。
export default defineConfig({
  testDir: "./e2e",
  timeout: 480_000,
  retries: 0,
  use: {
    baseURL: process.env.E2E_BASE_URL ?? "http://localhost:8089",
    locale: "zh-CN",
    screenshot: "only-on-failure",
  },
  projects: [{ name: "chromium", use: { browserName: "chromium" } }],
});
