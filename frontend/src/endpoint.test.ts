import { describe, expect, it } from "vitest";
import { isRemoteEndpoint } from "./views/Settings";

describe("isRemoteEndpoint", () => {
  it("识别本机与 RFC1918 内网地址为本地", () => {
    expect(isRemoteEndpoint("http://localhost:11434/v1")).toBe(false);
    expect(isRemoteEndpoint("http://127.0.0.1:11434/v1")).toBe(false);
    expect(isRemoteEndpoint("http://host.docker.internal:11434/v1")).toBe(false);
    expect(isRemoteEndpoint("http://192.168.1.10:11434/v1")).toBe(false);
    expect(isRemoteEndpoint("http://10.0.0.5/v1")).toBe(false);
    expect(isRemoteEndpoint("http://172.16.0.1/v1")).toBe(false);
    expect(isRemoteEndpoint("http://172.31.255.1/v1")).toBe(false);
  });

  it("子串伪装或公网地址一律判定为远程", () => {
    expect(isRemoteEndpoint("https://10.evil.com/v1")).toBe(true);
    expect(isRemoteEndpoint("https://evil.com/?next=localhost")).toBe(true);
    expect(isRemoteEndpoint("https://api.moonshot.cn/v1")).toBe(true);
    expect(isRemoteEndpoint("http://172.105.1.1/v1")).toBe(true);
    expect(isRemoteEndpoint("not-a-url")).toBe(true);
  });
});
