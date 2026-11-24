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
});
