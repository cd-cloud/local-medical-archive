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

  it("导出到 iPhone 使用 POST 请求体传递备份密码,不拼入 URL", async () => {
    const exportCalls: { url: string; method: string; body?: string; csrf?: string }[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method ?? "GET";
      if (url === "/api/system/backup/export-portable") {
        exportCalls.push({
          url, method, body: String(init?.body),
          csrf: (init?.headers as Record<string, string>)?.["X-CSRF-Token"],
        });
        return new Response(new Blob(["PK-backup"]), {
          status: 200,
          headers: { "Content-Disposition": 'attachment; filename="test.lma-backup"' },
        });
      }
      if (url === "/api/ai/config") {
        return new Response(JSON.stringify({
          enabled: false, provider: "none", base_url: "", model: "",
          allow_remote: false, has_api_key: false, api_key_masked: "", source: "env",
        }));
      }
      if (url === "/api/meta") {
        return new Response(JSON.stringify({
          archive_backend: "paperless", medical_analysis_provider: "medme",
          fhir_mapping_version: "r4-local-v1", ai: { enabled: false, provider: "none", remote_allowed: false },
        }));
      }
      if (url === "/api/system/info") {
        return new Response(JSON.stringify({
          version: "0.2.1", archive: { backend: "paperless", ok: true, detail: null },
          analysis: { active_provider: "medme+rules", medme_available: true },
          storage: { db_size_bytes: 1024, disk_free_bytes: 1024 ** 3, documents: 0, encounters: 0, observations: 0 },
          demo_loaded: false,
        }));
      }
      return new Response(JSON.stringify([]));
    }));
    vi.stubGlobal("URL", Object.assign(URL, {
      createObjectURL: vi.fn(() => "blob:mock"),
      revokeObjectURL: vi.fn(),
    }));
    const clickSpy = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {});
    render(<Settings members={[]} onMembersChange={() => {}} />);
    const user = userEvent.setup();
    const pwInput = await screen.findByPlaceholderText("备份密码(可选,AES 加密)");
    await user.type(pwInput, "portable-secret-1");
    await user.click(screen.getByRole("button", { name: "导出到 iPhone" }));
    await waitFor(() => expect(exportCalls.length).toBe(1));
    expect(exportCalls[0].method).toBe("POST");
    expect(exportCalls[0].url).not.toContain("portable-secret-1");
    expect(exportCalls[0].csrf).toBe("t");
    expect(JSON.parse(exportCalls[0].body!)).toEqual({ password: "portable-secret-1" });
    clickSpy.mockRestore();
  });

  it("切换 DeepSeek 预设自动填充官方地址与模型并保存", async () => {
    const putBodies: Record<string, unknown>[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method ?? "GET";
      if (url === "/api/ai/config" && method === "GET") {
        return new Response(JSON.stringify({
          enabled: false, provider: "none", base_url: "", model: "",
          allow_remote: false, has_api_key: false, api_key_masked: "", source: "env",
        }));
      }
      if (url === "/api/ai/config" && method === "PUT") {
        putBodies.push(JSON.parse(String(init?.body)));
        return new Response(JSON.stringify({
          enabled: true, provider: "deepseek", base_url: "https://api.deepseek.com",
          model: "deepseek-flash", allow_remote: true,
          has_api_key: true, api_key_masked: "sk-****abcd", source: "database",
        }));
      }
      if (url === "/api/meta") {
        return new Response(JSON.stringify({
          archive_backend: "paperless", medical_analysis_provider: "medme",
          fhir_mapping_version: "r4-local-v1", ai: { enabled: true, provider: "deepseek", remote_allowed: true },
        }));
      }
      if (url === "/api/system/info") {
        return new Response(JSON.stringify({
          version: "0.2.17", archive: { backend: "paperless", ok: true, detail: null },
          analysis: { active_provider: "rules", medme_available: false },
          storage: { db_size_bytes: 1024, disk_free_bytes: 1024 ** 3, documents: 0, encounters: 0, observations: 0 },
          demo_loaded: false,
        }));
      }
      return new Response(JSON.stringify([]));
    }));
    render(<Settings members={[]} onMembersChange={() => {}} />);
    const user = userEvent.setup();
    const providerSelect = await screen.findByRole("combobox");
    await user.selectOptions(providerSelect, "deepseek");
    expect(screen.getByDisplayValue("https://api.deepseek.com")).toBeInTheDocument();
    expect(screen.getByDisplayValue("deepseek-flash")).toBeInTheDocument();
    await user.type(screen.getByPlaceholderText("远程服务必填,仅存于后端本地数据库"), "sk-deepseek-test-1234");
    await user.click(screen.getByRole("checkbox"));
    await user.click(screen.getByRole("button", { name: "保存 AI 设置" }));
    await waitFor(() => expect(putBodies.length).toBe(1));
    expect(putBodies[0]).toMatchObject({
      enabled: true, provider: "deepseek", base_url: "https://api.deepseek.com",
      model: "deepseek-flash", api_key: "sk-deepseek-test-1234", allow_remote: true,
    });
  });
});
