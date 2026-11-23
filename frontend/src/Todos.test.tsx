import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Todos from "./views/Todos";
import { setCsrf } from "./api";

const MEMBERS = [{ id: "m1", display_name: "甲", birth_year: null, notes: null }];

function makeTodo(over: Partial<Record<string, unknown>> = {}) {
  return {
    id: "t1", member_id: "m1", encounter_id: null, source_document_id: null,
    action_type: "followup", title: "复查肾功能", instructions_text: null,
    due_at: "2026-11-20", status: "pending", overdue: false,
    source_snippet: null, source_type: "manual", ...over,
  };
}

function mockApi(items: unknown[]) {
  const calls: { url: string; method: string }[] = [];
  vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    const method = init?.method ?? "GET";
    calls.push({ url, method });
    if (url.includes("/complete")) return new Response(JSON.stringify({}));
    if (url.includes("/api/action-items")) return new Response(JSON.stringify(items));
    return new Response("{}", { status: 404 });
  }));
  return calls;
}

describe("Todos", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
  });

  it("逾期待办显示红色徽章", async () => {
    mockApi([makeTodo({ overdue: true })]);
    render(<Todos member={MEMBERS[0]} members={MEMBERS} />);
    expect(await screen.findByText("已逾期")).toBeInTheDocument();
  });

  it("完成按钮调用 complete 并刷新", async () => {
    const calls = mockApi([makeTodo()]);
    render(<Todos member={MEMBERS[0]} members={MEMBERS} />);
    await screen.findByText("复查肾功能");
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "完成" }));
    await waitFor(() =>
      expect(calls.some((c) => c.url.includes("/complete") && c.method === "POST")).toBe(true));
  });

  it("已完成的不显示操作按钮", async () => {
    mockApi([makeTodo({ status: "done" })]);
    render(<Todos member={MEMBERS[0]} members={MEMBERS} />);
    await screen.findByText("复查肾功能");
    expect(screen.queryByRole("button", { name: "完成" })).not.toBeInTheDocument();
    expect(screen.getAllByText("已完成").length).toBeGreaterThan(0);
  });
});
