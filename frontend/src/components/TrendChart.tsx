import { useEffect, useRef } from "react";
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

export default function TrendChart({ unit, points }: { unit: string; points: Point[] }) {
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!ref.current || points.length === 0) return;
    const chart = echarts.init(ref.current);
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
      title: { text: unit, left: 0, top: 0, textStyle: { fontSize: 12, color: "#6b7280" } },
      tooltip: { trigger: "axis" },
      xAxis: {
        type: "time",
        min: Math.min(...times) - pad,
        max: Math.max(...times) + pad,
        axisLabel: { fontSize: 11, hideOverlap: true },
      },
      yAxis: { type: "value", scale: true },
      series: [{
        type: "line", smooth: true, symbolSize: 7,
        data: points.map((p) => [p.observed_at, p.value]),
        lineStyle: { color: "#0f766e" },
        itemStyle: { color: "#0f766e" },
        markArea: sameRef
          ? {
              silent: true,
              itemStyle: { color: "rgba(15, 118, 110, 0.07)" },
              data: [[{ yAxis: lows[0] }, { yAxis: highs[0] }]],
              label: { show: true, position: "insideTop", fontSize: 10, color: "#6b7280",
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
  }, [unit, points]);

  if (points.length === 0) return null;
  return <div ref={ref} className="mt-2 h-56 w-full" />;
}
