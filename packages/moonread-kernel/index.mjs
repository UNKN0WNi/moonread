// MoonRead 内核 npm 包入口。
//
// 内核以 js 目标编译为可执行模块（dist/kernel-json.js），本包装以子进程方式
// 调用它，保持与 native / wasm-gc 完全相同的 JSON 门面输出。这样 JS 宿主
// （Web 壳 / 桌面 WebView）与 Python 导出器、Rust/Go 宿主看到的是同一份
// 事实源数据。需要零子进程嵌入时，请使用 wasm-gc + sdk/wit 的宿主绑定。
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

const here = path.dirname(fileURLToPath(import.meta.url));
export const KERNEL_VERSION = "0.1.0";

function cliPath() {
  return path.join(here, "dist", "kernel-json.js");
}

/**
 * 打开书并返回内核 JSON 报告（同步）。
 * @param {string} epubPath
 * @param {{backend?: "null"|"crater"}} [options]
 * @returns {object}
 */
export function report(epubPath, options = {}) {
  const args = [cliPath(), epubPath];
  if (options.backend === "crater") args.push("--crater");
  const r = spawnSync(process.execPath, args, {
    encoding: "utf-8",
    maxBuffer: 256 * 1024 * 1024,
  });
  if (r.error) throw r.error;
  if (r.status !== 0) {
    throw new Error((r.stderr || r.stdout || `kernel exited ${r.status}`).trim());
  }
  const text = r.stdout || "";
  const start = text.indexOf("{");
  if (start < 0) throw new Error("kernel returned no JSON");
  return JSON.parse(text.slice(start));
}

/** 返回原始 JSON 文本。 */
export function reportText(epubPath, options = {}) {
  return JSON.stringify(report(epubPath, options));
}

export default { report, reportText, KERNEL_VERSION };
