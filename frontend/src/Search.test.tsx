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

  it("药名搜索展示用药分组并可跳转所属就诊", async () => {
    const structured = {
      encounters: [], documents: [], observations: [], action_items: [], expenses: [],
      medications: [{
        id: "m1", drug_name: "盐酸二甲双胍缓释片", dosage: "0.5g", frequency: "每日2次 口服",
        is_active: true, encounter_id: "e9", document_id: null, start_date: "2026-12-05",
      }],
    };
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("/api/conditions")) return new Response(JSON.stringify([]));
      if (url.startsWith("/api/search")) {
        return new Response(JSON.stringify({
          keyword: "二甲双胍", structured, fulltext: { available: true, items: [] },
        }));
      }
      return new Response("{}", { status: 404 });
    }));
    render(<Search members={[]} defaultMemberId="" />);
    const user = userEvent.setup();
    await user.type(screen.getByPlaceholderText("医院、药名、检查项目、关键词…"), "二甲双胍");
    await user.click(screen.getByRole("button", { name: "搜索" }));
    expect(await screen.findByText("用药记录(1)")).toBeInTheDocument();
    await user.click(screen.getByText("盐酸二甲双胍缓释片"));
    await waitFor(() => expect(window.location.hash).toBe("#/encounter/e9"));
  });
});
