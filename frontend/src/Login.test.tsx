import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Login from "./views/Login";
import { setCsrf } from "./api";

function mockStatus(initialized: boolean) {
  vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input);
    if (url.includes("/api/auth/status")) {
      return new Response(JSON.stringify({ initialized, authenticated: false }));
    }
    if (url.includes("/api/auth/setup") || url.includes("/api/auth/login")) {
      return new Response(JSON.stringify({ ok: true, csrf_token: "t" }));
    }
    return new Response("{}", { status: 404 });
  }));
}

describe("Login", () => {
  beforeEach(() => {
    setCsrf(null);
    vi.restoreAllMocks();
  });

  it("未初始化时显示创建密码(两次输入)", async () => {
    mockStatus(false);
    render(<Login onLogin={() => {}} />);
    expect(await screen.findByText("首次使用,请创建本地管理员密码")).toBeInTheDocument();
    expect(screen.getByLabelText("再次输入密码")).toBeInTheDocument();
  });

  it("两次密码不一致时报错且不提交", async () => {
    mockStatus(false);
    const onLogin = vi.fn();
    render(<Login onLogin={onLogin} />);
    await screen.findByText("首次使用,请创建本地管理员密码");
    const user = userEvent.setup();
    await user.type(screen.getByLabelText("密码(至少 8 位)"), "password-1");
    await user.type(screen.getByLabelText("再次输入密码"), "password-2");
    await user.click(screen.getByRole("button", { name: "创建并登录" }));
    expect(await screen.findByText("两次输入的密码不一致")).toBeInTheDocument();
    expect(onLogin).not.toHaveBeenCalled();
  });

  it("已初始化时登录成功回调", async () => {
    mockStatus(true);
    const onLogin = vi.fn();
    render(<Login onLogin={onLogin} />);
    await screen.findByText("请输入管理员密码登录");
    const user = userEvent.setup();
    await user.type(screen.getByLabelText("密码(至少 8 位)"), "password-1");
    await user.click(screen.getByRole("button", { name: "登录" }));
    await waitFor(() => expect(onLogin).toHaveBeenCalled());
  });
});
