import { beforeEach, describe, expect, it, vi } from "vitest";
import { api, ApiError, setCsrf } from "./api";

function mockFetch(status: number, body: unknown) {
  return vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) =>
    new Response(JSON.stringify(body), { status }));
}

describe("api 客户端", () => {
  beforeEach(() => {
    setCsrf(null);
    vi.restoreAllMocks();
  });

  it("GET 不带 CSRF 头", async () => {
    const f = mockFetch(200, []);
    vi.stubGlobal("fetch", f);
    await api.get("/api/members");
    const init = f.mock.calls[0][1] as unknown as RequestInit;
    const headers = init.headers as Record<string, string>;
    expect(headers["X-CSRF-Token"]).toBeUndefined();
  });

  it("写操作带 CSRF 头", async () => {
    setCsrf("token-123");
    const f = mockFetch(200, { ok: true });
    vi.stubGlobal("fetch", f);
    await api.post("/api/members", { display_name: "甲" });
    const init = f.mock.calls[0][1] as unknown as RequestInit;
    const headers = init.headers as Record<string, string>;
    expect(headers["X-CSRF-Token"]).toBe("token-123");
    expect(headers["Content-Type"]).toBe("application/json");
  });

  it("错误响应解析 detail 并抛 ApiError", async () => {
    vi.stubGlobal("fetch", mockFetch(400, { detail: "成员不存在" }));
    await expect(api.get("/api/x")).rejects.toThrow(ApiError);
    await expect(api.get("/api/x")).rejects.toThrow("成员不存在");
  });

  it("非 JSON 错误响应回退到 HTTP 状态", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response("oops", { status: 500 })));
    await expect(api.get("/api/x")).rejects.toThrow("HTTP 500");
  });
});
