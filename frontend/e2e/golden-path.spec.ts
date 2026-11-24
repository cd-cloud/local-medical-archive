import { expect, test } from "@playwright/test";
import path from "path";
import { fileURLToPath } from "url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

/**
 * 黄金流程 E2E(PRD §14.4 核心),跑在独立验证实例上。
 * 覆盖:登录 → 成员 → 上传 → 就诊归并 → 指标趋势 → 待办 → 费用 → 搜索 → AI 状态。
 * 数据全部为虚构演示样本。
 */

const PASSWORD = process.env.E2E_PASSWORD ?? "m1-verify-password";

// headless-shell 下 rAF 可能被节流,Playwright 稳定性检查会挂起;
// 侧边栏导航用 force 点击(已用 boundingBox 验证布局稳定)。
async function nav(page: import("@playwright/test").Page, name: string) {
  await page.getByRole("button", { name, exact: true }).click({ force: true });
}
const SAMPLES = path.resolve(__dirname, "../../samples/generated");

test.beforeEach(async ({ page }) => {
  await page.goto("/");
  const setup = page.getByText("首次使用,请创建本地管理员密码");
  const login = page.getByText("请输入管理员密码登录");
  await expect(setup.or(login)).toBeVisible();
  await page.getByLabel("密码(至少 8 位)").fill(PASSWORD);
  if (await setup.isVisible()) {
    await page.getByLabel("再次输入密码").fill(PASSWORD);
    await page.getByRole("button", { name: "创建并登录" }).click({ force: true });
  } else {
    await page.getByLabel("密码(至少 8 位)").press("Enter");
  }
  await expect(page.getByRole("button", { name: "首页" })).toBeVisible();
});

test("黄金流程:从上传到检索", async ({ page }) => {
  const stamp = Date.now().toString(36);
  const memberName = `E2E成员${stamp}`;
  const indicatorName = `E2E肌酐${stamp}`;
  const hospital = "虚构市第一人民医院";

  // 1. 首次进入弹出引导,直接创建第一位成员;已有成员时走设置页
  const onboarding = page.getByText("欢迎使用本地就诊档案");
  if (await onboarding.isVisible()) {
    await page.getByPlaceholder("如:本人 / 爸爸 / 妈妈").fill(memberName);
    await page.getByRole("button", { name: "创建并开始使用" }).click({ force: true });
  } else {
    await nav(page, "设置");
    await page.getByPlaceholder("姓名/称呼").fill(memberName);
    await page.getByRole("button", { name: "添加" }).click({ force: true });
    await expect(page.getByRole("main").getByText(memberName)).toBeVisible();
    await page.locator("aside select").selectOption({ label: memberName });
  }
  await expect(page.locator("aside select")).toHaveValue(/.+/);

  // 2. 收件箱上传检验报告,等待归档消费
  // (归档后端按内容哈希去重:每次运行生成唯一副本,避免命中历史重复)
  const fs = await import("fs");
  const os = await import("os");
  const uniqueSample = path.join(os.tmpdir(), `e2e-检验报告-${stamp}.pdf`);
  fs.writeFileSync(uniqueSample,
    Buffer.concat([fs.readFileSync(path.join(SAMPLES, "检验报告-虚构演示.pdf")),
                   Buffer.from(`\n% e2e-${stamp}\n`)]));
  await nav(page, "收件箱");
  await page.locator('input[type="file"]').first().setInputFiles(uniqueSample);
  await expect(page.getByText(`e2e-检验报告-${stamp}`).first()).toBeVisible({ timeout: 15000 });
  await expect(page.getByText("已归档").first()).toBeVisible({ timeout: 300000 });

  // 3. 新建就诊并进详情
  await nav(page, "就诊");
  await page.getByRole("button", { name: "新建就诊" }).first().click({ force: true });
  await page.getByLabel("就诊日期").fill("2026-11-01");
  await page.getByLabel("医院").fill(hospital);
  await page.getByLabel("科室").fill("肾内科");
  await page.getByRole("button", { name: "保存" }).click({ force: true });
  await page.getByText(hospital).first().click({ force: true });
  await expect(page.getByText("原始单据")).toBeVisible();

  // 4. 从收件箱移入单据
  await page.getByLabel("从收件箱移入").selectOption({ label: `e2e-检验报告-${stamp}` });
  await expect(page.getByText(`e2e-检验报告-${stamp}`).first()).toBeVisible();

  // 5. 指标:先建字典,再录入,再看趋势
  await nav(page, "指标");
  await page.getByRole("button", { name: "指标字典", exact: true }).click({ force: true });
  await page.getByPlaceholder("标准名").fill(indicatorName);
  await page.getByPlaceholder("别名,逗号分隔").fill("Cr");
  await page.getByRole("button", { name: "添加", exact: true }).last().click({ force: true });
  await page.getByRole("button", { name: "关闭" }).click({ force: true });
  await page.getByRole("button", { name: "录入指标" }).click({ force: true });
  await page.getByRole("combobox", { name: "指标", exact: true }).selectOption({ label: indicatorName });
  await page.getByLabel("检测日期").fill("2026-11-01");
  await page.getByLabel("数值").fill("87");
  await page.getByLabel("单位").fill("umol/L");
  await page.getByRole("button", { name: "保存" }).click({ force: true });
  await page.getByLabel("选择指标查看趋势").selectOption({ label: indicatorName });
  await expect(page.getByText("单位:umol/L")).toBeVisible();
  await expect(page.getByText("87 umol/L").first()).toBeVisible();

  // 6. 待办:新建并完成
  await nav(page, "待办");
  await page.getByRole("button", { name: "新建待办" }).click({ force: true });
  await page.getByLabel("标题").fill("E2E 复查提醒");
  await page.getByRole("button", { name: "保存" }).click({ force: true });
  await expect(page.getByText("E2E 复查提醒")).toBeVisible();
  await page.getByRole("button", { name: "完成" }).first().click({ force: true });
  // 完成后该待办从"待处理"筛选中消失
  await expect(page.getByText("E2E 复查提醒")).toHaveCount(0);

  // 7. 费用:录入并核对汇总
  await nav(page, "费用");
  await page.getByRole("button", { name: "录入费用" }).click({ force: true });
  await page.getByLabel("关联就诊(必选)").selectOption({ label: `2026-11-01 ${hospital}` });
  await page.getByLabel("总费用(元)").fill("310.00");
  await page.getByLabel("自付(元)").fill("130.00");
  await page.getByRole("button", { name: "保存" }).click({ force: true });
  await expect(page.getByText("¥310.00").first()).toBeVisible();

  // 8. 统一搜索(结构化 + 全文),点击结构化就诊结果直达详情
  await nav(page, "搜索");
  await page.getByPlaceholder("医院、药名、检查项目、关键词…").fill(hospital);
  await page.getByRole("main").getByRole("button", { name: "搜索", exact: true }).click({ force: true });
  await expect(page.getByText("全文结果", { exact: false })).toBeVisible();
  await page.getByRole("button", { name: new RegExp(`2026-11-01.*${hospital}`) }).click({ force: true });
  await expect(page).toHaveURL(/#\/encounter\/.+/);
  await expect(page.getByText("原始单据", { exact: false }).first()).toBeVisible();
  await expect(page.getByText(`e2e-检验报告-${stamp}`).first()).toBeVisible();

  // 9. 设置页 AI 配置区与在线备份入口可见
  await nav(page, "设置");
  await expect(page.getByText("AI 接入")).toBeVisible();
  await expect(page.getByRole("button", { name: "测试连接" })).toHaveCount(0);
  await expect(page.getByRole("button", { name: /下载完整备份/ })).toBeVisible();
});
