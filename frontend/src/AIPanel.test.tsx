import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import AIPanel from "./components/AIPanel";
import { setCsrf } from "./api";

const ENABLED = {
  enabled: true, provider: "kimi", model: "kimi-k3.1-pro",
  remote_allowed: true, error: null, note: "",
};
const DISABLED = { ...ENABLED, enabled: false, provider: "none" };

const PROPOSAL = {
  id: "p1", task_type: "encounter_summary", target_type: "encounter",
  target_id: "e1", payload: { summary: "血压控制平稳。" },
  provider: "kimi", model: "kimi-k3.1-pro", status: "pending",
};

function mockApi({ enabled = true, proposals = [] as unknown[] } = {}) {
  const calls: { url: string; method: string; body?: unknown }[] = [];
  vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    const method = init?.method ?? "GET";
    calls.push({ url, method, body: init?.body ? JSON.parse(String(init.body)) : undefined });
    if (url.includes("/api/ai/status")) {
      return new Response(JSON.stringify(enabled ? ENABLED : DISABLED));
    }
    if (url.includes("/api/ai/proposals") && method === "GET") {
      return new Response(JSON.stringify(proposals));
    }
    if (url.includes("/api/ai/proposals") && method === "POST") {
      return new Response(JSON.stringify(PROPOSAL), { status: 201 });
    }
    if (url.includes("/accept") || url.includes("/reject")) {
      return new Response(JSON.stringify({ ok: true }));
    }
    return new Response("{}", { status: 404 });
  }));
  return calls;
}

describe("AIPanel", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
  });

  it("AI 未启用时不渲染", async () => {
    mockApi({ enabled: false });
    const { container } = render(
      <AIPanel targetType="encounter" targetId="e1" taskTypes={["encounter_summary"]} onChanged={() => {}} />
    );
    await waitFor(() => expect(container).toBeEmptyDOMElement());
  });

  it("生成提案并展示,确认后回调 onChanged", async () => {
    const calls = mockApi({ proposals: [PROPOSAL] });
    const onChanged = vi.fn();
    render(
      <AIPanel targetType="encounter" targetId="e1" taskTypes={["encounter_summary"]} onChanged={onChanged} />
    );
    // 提案内容渲染
    expect(await screen.findByText("血压控制平稳。")).toBeInTheDocument();
    expect(screen.getByText(/仅为候选/)).toBeInTheDocument();

    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "确认采用" }));
    await waitFor(() => expect(onChanged).toHaveBeenCalled());
    expect(calls.some((c) => c.url.includes("/accept") && c.method === "POST")).toBe(true);
  });

  it("驳回调用 reject 且不触发 onChanged", async () => {
    const calls = mockApi({ proposals: [PROPOSAL] });
    const onChanged = vi.fn();
    render(
      <AIPanel targetType="encounter" targetId="e1" taskTypes={["encounter_summary"]} onChanged={onChanged} />
    );
    await screen.findByText("血压控制平稳。");
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "驳回" }));
    await waitFor(() =>
      expect(calls.some((c) => c.url.includes("/reject") && c.method === "POST")).toBe(true));
    expect(onChanged).not.toHaveBeenCalled();
  });
});
