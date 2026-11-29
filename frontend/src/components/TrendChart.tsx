import { useEffect, useRef, useState } from "react";
import * as echarts from "echarts/core";
import { LineChart } from "echarts/charts";
import {
  GridComponent,
  MarkAreaComponent,
  TitleComponent,
  TooltipComponent,
} from "echarts/components";
import { CanvasRenderer } from "echarts/renderers";

echarts.use([LineChart, GridComponent, TooltipComponent, TitleComponent, MarkAreaComponent, CanvasRenderer]);

type Point = {
  observed_at: string; value: number;
  reference_low: number | null; reference_high: number | null;
};

function isAbnormal(p: Point): "high" | "low" | null {
  if (p.reference_high != null && p.value > p.reference_high) return "high";
  if (p.reference_low != null && p.value < p.reference_low) return "low";
  return null;
}

export default function TrendChart({ unit, points }: { unit: string; points: Point[] }) {
  const ref = useRef<HTMLDivElement>(null);
  const [themeTick, setThemeTick] = useState(0);

  useEffect(() => {
    const bump = () => setThemeTick((n) => n + 1);
    const mo = new MutationObserver(bump);
    mo.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
    const mq = typeof window.matchMedia === "function"
      ? window.matchMedia("(prefers-color-scheme: dark)")
      : null;
    mq?.addEventListener?.("change", bump);
    return () => {
      mo.disconnect();
      mq?.removeEventListener?.("change", bump);
    };
  }, []);

  useEffect(() => {
    if (!ref.current || points.length === 0) return;
    const chart = echarts.init(ref.current);
    const styles = getComputedStyle(document.documentElement);
    const primaryColor = styles.getPropertyValue("--theme-primary").trim() || "#0f766e";
    const secondaryColor = styles.getPropertyValue("--theme-ink-secondary").trim() || "#6b7280";
    const lineColor = styles.getPropertyValue("--theme-line").trim() || "#e5e7eb";

    const lows = points.map((p) => p.reference_low).filter((v) => v != null);
    const highs = points.map((p) => p.reference_high).filter((v) => v != null);
    const sameRef =
      lows.length === points.length &&
      highs.length === points.length &&
      new Set(lows).size === 1 &&
      new Set(highs).size === 1;
    const times = points.map((p) => new Date(p.observed_at).getTime());
    const span = Math.max(...times) - Math.min(...times);
    const pad = Math.max(span * 0.3, 30 * 24 * 3600 * 1000);
    chart.setOption({
      grid: { left: 56, right: 16, top: 36, bottom: 28 },
      title: { text: unit, left: 0, top: 0, textStyle: { fontSize: 12, color: secondaryColor } },
      tooltip: {
        trigger: "axis",
        formatter: (params: unknown) => {
          const arr = Array.isArray(params) ? params : [params];
          const first = arr[0] as { dataIndex?: number } | undefined;
          const idx = first?.dataIndex ?? 0;
          const p = points[idx];
          if (!p) return "";
          const ab = isAbnormal(p);
          const tag = ab === "high" ? " ↑偏高" : ab === "low" ? " ↓偏低" : "";
          const refStr = p.reference_low != null || p.reference_high != null
            ? `<br/>参考: ${p.reference_low ?? "?"}–${p.reference_high ?? "?"}` : "";
          return `${p.observed_at.slice(0, 10)}<br/><b>${p.value} ${unit}${tag}</b>${refStr}`;
        },
      },
      xAxis: {
        type: "time",
        min: Math.min(...times) - pad,
        max: Math.max(...times) + pad,
        axisLabel: { fontSize: 11, color: secondaryColor, hideOverlap: true },
        axisLine: { lineStyle: { color: lineColor } },
      },
      yAxis: {
        type: "value",
        scale: true,
        axisLabel: { color: secondaryColor },
        splitLine: { lineStyle: { color: lineColor, opacity: 0.5 } },
      },
      series: [{
        type: "line", smooth: true, symbolSize: 8,
        data: points.map((p) => {
          const ab = isAbnormal(p);
          return {
            value: [p.observed_at, p.value],
            itemStyle: {
              color: ab === "high" ? "#dc2626" : ab === "low" ? "#d97706" : primaryColor,
            },
          };
        }),
        lineStyle: { color: primaryColor },
        markArea: sameRef
          ? {
              silent: true,
              itemStyle: { color: "rgba(15, 118, 110, 0.08)" },
              data: [[{ yAxis: lows[0] }, { yAxis: highs[0] }]],
              label: { show: true, position: "insideTop", fontSize: 10, color: secondaryColor,
                formatter: `参考 ${lows[0]}–${highs[0]}` },
            }
          : undefined,
      }],
    });
    const onResize = () => chart.resize();
    window.addEventListener("resize", onResize);
    return () => {
      window.removeEventListener("resize", onResize);
      chart.dispose();
    };
  }, [unit, points, themeTick]);

  if (points.length === 0) return null;
  return <div ref={ref} className="mt-2 h-56 w-full" />;
}
