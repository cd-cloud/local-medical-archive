import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Settings from "./views/Settings";
import { setCsrf } from "./api";

describe("Settings", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
  });

  it("加载 AI 配置并支持测试连接与保存", async () => {
    const calls: { url: string; method: string }[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method ?? "GET";
      calls.push({ url, method });
      if (url === "/api/ai/config" && method === "GET") {
        return new Response(JSON.stringify({
          enabled: true, provider: "kimi", base_url: "https://api.moonshot.cn/v1",
          model: "kimi-k2-0905-preview", allow_remote: true,
          has_api_key: true, api_key_masked: "sk-****1234", source: "database",
        }));
      }
      if (url === "/api/ai/config" && method === "PUT") {
        return new Response(JSON.stringify({
          enabled: true, provider: "kimi", base_url: "https://api.moonshot.cn/v1",
          model: "kimi-k2-0905-preview", allow_remote: true,
          has_api_key: true, api_key_masked: "sk-****1234", source: "database",
        }));
      }
      if (url === "/api/ai/test") {
        return new Response(JSON.stringify({ ok: true, model: "kimi-k2-0905-preview", elapsed_ms: 120 }));
      }
      if (url === "/api/meta") {
        return new Response(JSON.stringify({
          archive_backend: "paperless", medical_analysis_provider: "medme",
          fhir_mapping_version: "r4-local-v1", ai: { enabled: true, provider: "kimi", remote_allowed: true },
        }));
      }
      if (url === "/api/system/info") {
        return new Response(JSON.stringify({
          version: "0.2.0", archive: { backend: "paperless", ok: true, detail: null },
          analysis: { active_provider: "medme", medme_available: true },
          storage: { db_size_bytes: 1024, disk_free_bytes: 1024 ** 3, documents: 0, encounters: 0, observations: 0 },
          demo_loaded: false,
        }));
      }
      return new Response(JSON.stringify([]));
    }));
    render(<Settings members={[]} onMembersChange={() => {}} />);
    expect(await screen.findByText(/已保存:sk-\*\*\*\*1234/)).toBeInTheDocument();
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "测试连接" }));
    expect(await screen.findByText(/连接成功/)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "保存 AI 设置" }));
    await waitFor(() =>
      expect(calls.some((c) => c.url === "/api/ai/config" && c.method === "PUT")).toBe(true));
  });
});
