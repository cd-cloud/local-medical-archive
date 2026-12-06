import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import AnalysisPanel from "./components/AnalysisPanel";
import { setCsrf } from "./api";

describe("AnalysisPanel", () => {
  beforeEach(() => {
    setCsrf("t");
    vi.restoreAllMocks();
  });

  it("并排展示原件预览与 OCR 全文切换,支持确认候选", async () => {
    const calls: string[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (init?.method === "POST") calls.push(url);
      if (url.endsWith("/api/documents/d1/analysis")) {
        return new Response(JSON.stringify([{
          id: "r1", provider: "rule", provider_version: "0.1", status: "success",
          error_code: null,
          output: {
            warnings: [],
            candidates: [{
              kind: "observation", provider: "rule", confidence: 0.4,
              value: { name: "肌酐", value_numeric: 87, unit: "umol/L" },
              source: { page: null, snippet: "肌酐 87 umol/L" },
            }],
          },
        }]));
      }
      if (url.endsWith("/api/documents/d1/ocr")) {
        return new Response(JSON.stringify({ ocr_text: "报告全文:肌酐 87 umol/L", available: true }));
      }
      if (url.endsWith("/api/documents/d1")) {
        return new Response(JSON.stringify({ id: "d1", title: "检验报告", mime_type: "application/pdf" }));
      }
      return new Response(JSON.stringify({ ok: true }));
    }));
    render(<AnalysisPanel docId="d1" onClose={() => {}} />);
    expect(await screen.findByText(/医疗分析对照 · 检验报告/)).toBeInTheDocument();
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "OCR 全文" }));
    expect(await screen.findByText(/报告全文:肌酐/)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "确认" }));
    await waitFor(() => expect(calls.some((u) => u.includes("/api/analysis-runs/r1/confirm"))).toBe(true));
  });

  it("全部确认会携带输入框中的修改值", async () => {
    const bodies: Record<string, unknown>[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes("/confirm-all")) {
        bodies.push(JSON.parse(String(init?.body)));
        return new Response(JSON.stringify({ ok: true, confirmed_count: 1, confirmed_indices: [0], errors: [] }));
      }
      if (url.endsWith("/api/documents/d1/analysis")) {
        return new Response(JSON.stringify([{
          id: "r1", provider: "medme+rules", provider_version: "1", status: "success", error_code: null,
          output: {
            warnings: [],
            candidates: [{
              kind: "observation", provider: "medme", confidence: 0.8,
              value: { name: "肌酐", value_numeric: 87, unit: "umol/L" },
              source: { page: null, snippet: "肌酐 87" },
            }],
          },
        }]));
      }
      if (url.endsWith("/api/documents/d1/ocr")) return new Response(JSON.stringify({ ocr_text: "x" }));
      if (url.endsWith("/api/documents/d1")) {
        return new Response(JSON.stringify({ id: "d1", title: "报告", mime_type: "application/pdf", ingest_status: "consumed" }));
      }
      return new Response(JSON.stringify({ ok: true }));
    }));
    render(<AnalysisPanel docId="d1" onClose={() => {}} />);
    const valInput = await screen.findByLabelText("候选1数值");
    const user = userEvent.setup();
    await user.clear(valInput);
    await user.type(valInput, "90.5");
    await user.click(screen.getByRole("button", { name: /全部确认/ }));
    await waitFor(() => expect(bodies.length).toBe(1));
    expect(bodies[0]).toEqual({ overrides_by_index: { "0": { value_numeric: 90.5 } } });
  });

  it("支持修正指标参考上限与费用医保金额后再全部确认", async () => {
    const bodies: Record<string, unknown>[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes("/confirm-all")) {
        bodies.push(JSON.parse(String(init?.body)));
        return new Response(JSON.stringify({ ok: true, confirmed_count: 2, confirmed_indices: [0, 1], errors: [] }));
      }
      if (url.endsWith("/api/documents/d1/analysis")) {
        return new Response(JSON.stringify([{
          id: "r1", provider: "medme+rules", provider_version: "1", status: "success", error_code: null,
          output: {
            warnings: [],
            candidates: [
              {
                kind: "observation", provider: "medme", confidence: 0.8,
                value: { name: "肌酐", value_numeric: 87, unit: "umol/L", reference_low: 41, reference_high: 81 },
                source: { page: null, snippet: "肌酐 87" },
              },
              {
                kind: "expense", provider: "rule", confidence: 0.9,
                value: { amount_yuan: "486.50", self_pay_yuan: "174.50", insurance_paid_yuan: "310.00" },
                source: { page: null, snippet: "发票" },
              },
            ],
          },
        }]));
      }
      if (url.endsWith("/api/documents/d1/ocr")) return new Response(JSON.stringify({ ocr_text: "x" }));
      if (url.endsWith("/api/documents/d1")) {
        return new Response(JSON.stringify({ id: "d1", title: "报告", mime_type: "application/pdf", ingest_status: "consumed" }));
      }
      return new Response(JSON.stringify({ ok: true }));
    }));
    render(<AnalysisPanel docId="d1" onClose={() => {}} />);
    const highInput = await screen.findByLabelText("候选1参考上限");
    const insInput = screen.getByLabelText("候选2医保金额");
    const user = userEvent.setup();
    await user.clear(highInput);
    await user.type(highInput, "97");
    await user.clear(insInput);
    await user.type(insInput, "312.00");
    await user.click(screen.getByRole("button", { name: /全部确认/ }));
    await waitFor(() => expect(bodies.length).toBe(1));
    expect(bodies[0]).toEqual({
      overrides_by_index: { "0": { reference_high: 97 }, "1": { insurance_paid_yuan: "312.00" } },
    });
  });

  it("支持修改用药候选的名称、剂量与频次后确认", async () => {
    const bodies: Record<string, unknown>[] = [];
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes("/confirm-all")) {
        bodies.push(JSON.parse(String(init?.body)));
        return new Response(JSON.stringify({ ok: true, confirmed_count: 1, confirmed_indices: [0], errors: [] }));
      }
      if (url.endsWith("/api/documents/d1/analysis")) {
        return new Response(JSON.stringify([{
          id: "r1", provider: "rule", provider_version: "1", status: "success", error_code: null,
          output: {
            warnings: [],
            candidates: [{
              kind: "medication", provider: "rule", confidence: 0.8,
              value: { name: "阿莫西林胶囊", dosage: "0.25g", frequency: "每日3次 口服", duration_text: "7天" },
              source: { page: null, snippet: "阿莫西林胶囊" },
            }],
          },
        }]));
      }
      if (url.endsWith("/api/documents/d1/ocr")) return new Response(JSON.stringify({ ocr_text: "处方" }));
      if (url.endsWith("/api/documents/d1")) {
        return new Response(JSON.stringify({ id: "d1", title: "处方", mime_type: "application/pdf", ingest_status: "consumed" }));
      }
      return new Response(JSON.stringify({ ok: true }));
    }));
    render(<AnalysisPanel docId="d1" onClose={() => {}} />);
    expect(await screen.findByText("用药")).toBeInTheDocument();
    const dose = screen.getByLabelText("候选1剂量");
    const user = userEvent.setup();
    await user.clear(dose);
    await user.type(dose, "0.5g");
    await user.click(screen.getByRole("button", { name: /全部确认/ }));
    await waitFor(() => expect(bodies.length).toBe(1));
    expect(bodies[0]).toEqual({ overrides_by_index: { "0": { dosage: "0.5g" } } });
  });
});
