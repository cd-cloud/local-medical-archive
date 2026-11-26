import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Inbox from "./views/Inbox";
import { setCsrf, type Member } from "./api";

const MEMBER: Member = { id: "m1", display_name: "妈妈", birth_year: 1958, notes: null };
const DOCS = [
  {
    id: "d1", archive_backend: "fake", archive_document_id: "1", member_id: "m1",
    encounter_id: null, title: "生化全套", document_type: "lab_report",
    document_date: "2026-11-20", hospital: "市一医院", original_filename: "a.pdf",
    mime_type: "application/pdf", sha256: "a", ingest_status: "consumed",
    ocr_status: "done", analysis_status: "done", created_at: null,
  },
  {
    id: "d2", archive_backend: "fake", archive_document_id: "2", member_id: "m1",
    encounter_id: null, title: "门诊病历", document_type: null,
    document_date: null, hospital: null, original_filename: "b.pdf",
    mime_type: "application/pdf", sha256: "b", ingest_status: "consumed",
    ocr_status: "done", analysis_status: "pending", created_at: null,
  },
];

describe("Inbox 一键整理", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
    window.location.hash = "#/inbox";
  });

  it("全选单据后一键整理成新就诊并带出已识别日期医院", async () => {
    const calls: { url: string; body?: any }[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.startsWith("/api/documents")) {
        if (init?.method === "PATCH") return new Response(JSON.stringify({}));
        return new Response(JSON.stringify(DOCS));
      }
      if (url.startsWith("/api/encounters/organize")) {
        calls.push({ url, body: JSON.parse(String(init?.body)) });
        return new Response(JSON.stringify({ encounter: { id: "enc-9" }, documents_moved: 2 }), { status: 201 });
      }
      if (url.startsWith("/api/encounters")) return new Response(JSON.stringify([]));
      if (url.startsWith("/api/ai/status")) return new Response(JSON.stringify({ enabled: false }));
      return new Response("{}", { status: 404 });
    }));
    render(<Inbox member={MEMBER} members={[MEMBER]} />);
    await screen.findByText("生化全套");
    const user = userEvent.setup();
    await user.click(screen.getByLabelText("全选"));
    await user.click(screen.getByRole("button", { name: "一键整理成新就诊" }));
    expect(await screen.findByDisplayValue("2026-11-20")).toBeInTheDocument();
    expect(screen.getByDisplayValue("市一医院")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "确认整理" }));
    await waitFor(() => expect(calls.length).toBe(1));
    expect(calls[0].body.document_ids).toEqual(["d1", "d2"]);
    expect(window.location.hash).toBe("#/encounter/enc-9");
  });

  it("所选单据跨不同日期时给出分批整理提醒", async () => {
    const mixed = [{ ...DOCS[0] }, { ...DOCS[1], document_date: "2026-10-05" }];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("/api/documents")) return new Response(JSON.stringify(mixed));
      if (url.startsWith("/api/encounters")) return new Response(JSON.stringify([]));
      if (url.startsWith("/api/ai/status")) return new Response(JSON.stringify({ enabled: false }));
      return new Response("{}", { status: 404 });
    }));
    render(<Inbox member={MEMBER} members={[MEMBER]} />);
    await screen.findByText("生化全套");
    const user = userEvent.setup();
    await user.click(screen.getByLabelText("全选"));
    await user.click(screen.getByRole("button", { name: "一键整理成新就诊" }));
    expect(await screen.findByText(/提醒:所选单据包含不同的日期或医院/)).toBeInTheDocument();
  });
});
