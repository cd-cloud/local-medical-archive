import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Search from "./views/Search";
import { setCsrf } from "./api";

describe("Search", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
    window.location.hash = "";
  });

  it("搜索结果可点击跳转到就诊详情", async () => {
    const empty = {
      encounters: [], documents: [], observations: [], action_items: [], expenses: [],
    };
    const withEncounter = {
      ...empty,
      encounters: [{ id: "e1", encounter_date: "2026-11-01", hospital: "市一医院", diagnosis_text: "复诊" }],
    };
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("/api/search/structured")) return new Response(JSON.stringify(withEncounter));
      if (url.startsWith("/api/search")) {
        return new Response(JSON.stringify({
          keyword: "市一", structured: withEncounter,
          fulltext: { available: true, items: [] },
        }));
      }
      return new Response("{}", { status: 404 });
    }));
    render(<Search members={[]} defaultMemberId="" />);
    const user = userEvent.setup();
    await user.type(screen.getByPlaceholderText("医院、药名、检查项目、关键词…"), "市一");
    await user.click(screen.getByRole("button", { name: "搜索" }));
    const item = await screen.findByText("详情 →");
    await user.click(item);
    await waitFor(() => expect(window.location.hash).toBe("#/encounter/e1"));
  });
});
