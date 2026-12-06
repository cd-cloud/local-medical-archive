import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import PendingReview from "./components/PendingReview";
import { setCsrf, type Member } from "./api";

const MEMBER: Member = { id: "m1", display_name: "甲", birth_year: null, notes: null };

describe("PendingReview", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
  });

  it("展示待确认指标并支持确认", async () => {
    const calls: { url: string; method: string }[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method ?? "GET";
      calls.push({ url, method });
      if (url.includes("/api/observations/pending")) {
        return new Response(JSON.stringify([{
          id: "o1", indicator_id: "i1", encounter_id: "e1", document_id: null,
          observed_at: "2026-11-01T00:00:00", value_numeric: 87, value_text: null,
          unit: "umol/L", source_snippet: null, source_type: "rule",
        }]));
      }
      if (url.includes("/api/indicators")) {
        return new Response(JSON.stringify([{ id: "i1", canonical_name: "肌酐" }]));
      }
      if (url.includes("/api/conditions/filters/unconfirmed")) {
        return new Response(JSON.stringify({ pending_encounter_links: [], pending_document_links: [] }));
      }
      if (url.includes("/api/expenses")) return new Response(JSON.stringify([]));
      if (url.includes("/api/medications")) return new Response(JSON.stringify([]));
      if (url.includes("/confirm")) return new Response(JSON.stringify({ ok: true }));
      return new Response("{}", { status: 404 });
    }));
    const onChanged = vi.fn();
    render(<PendingReview member={MEMBER} onClose={() => {}} onChanged={onChanged} />);
    expect(await screen.findByText("肌酐")).toBeInTheDocument();
    await userEvent.setup().click(screen.getByRole("button", { name: "确认" }));
    await waitFor(() => expect(onChanged).toHaveBeenCalled());
    expect(calls.some((c) => c.url.includes("/api/observations/o1/confirm") && c.method === "POST")).toBe(true);
  });

  it("展示待确认用药并支持确认", async () => {
    const calls: { url: string; method: string }[] = [];
    let pendingMeds: unknown[] = [{
      id: "med1", member_id: "m1", encounter_id: "e1", document_id: null,
      drug_name: "阿莫西林胶囊", dosage: "0.5g", frequency: "每日3次 口服",
      duration_text: "7天", start_date: "2026-12-05", is_active: true, notes: null, is_confirmed: false,
    }];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method ?? "GET";
      calls.push({ url, method });
      if (url.includes("/api/observations/pending")) return new Response(JSON.stringify([]));
      if (url.includes("/api/indicators")) return new Response(JSON.stringify([]));
      if (url.includes("/api/conditions/filters/unconfirmed")) {
        return new Response(JSON.stringify({ pending_encounter_links: [], pending_document_links: [] }));
      }
      if (url.includes("/api/expenses")) return new Response(JSON.stringify([]));
      if (url.includes("/api/medications/med1/confirm") && method === "POST") {
        pendingMeds = [];
        return new Response(JSON.stringify({ id: "med1", is_confirmed: true }));
      }
      if (url.includes("/api/medications")) return new Response(JSON.stringify(pendingMeds));
      return new Response("{}", { status: 404 });
    }));
    const onChanged = vi.fn();
    render(<PendingReview member={MEMBER} onClose={() => {}} onChanged={onChanged} />);
    expect(await screen.findByText("待确认用药(1)")).toBeInTheDocument();
    await userEvent.setup().click(screen.getByRole("button", { name: "确认" }));
    await waitFor(() => expect(onChanged).toHaveBeenCalled());
    expect(calls.some((c) => c.url.includes("/api/medications/med1/confirm") && c.method === "POST")).toBe(true);
    expect(await screen.findByText("没有待确认的记录")).toBeInTheDocument();
  });
});
