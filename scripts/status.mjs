#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const HOME = os.homedir();
const WINDOW_LABELS = {
  rolling: "滚动窗口",
  weekly: "每周",
  monthly: "每月",
};
const STATUS_LABELS = {
  ok: "正常",
  "rate-limited": "已触发限流",
};

function intlDateTime(iso) {
  if (typeof iso !== "string" || iso === "") {
    return "未知";
  }
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) {
    return iso;
  }
  return new Intl.DateTimeFormat("zh-CN", {
    month: "numeric",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).format(date);
}

function localDateKey(date) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

function candidateConsoleDirs() {
  const dirs = [];
  if (process.env.OPENCODE_CONSOLE_DATA_DIR) {
    dirs.push(process.env.OPENCODE_CONSOLE_DATA_DIR);
  }
  const xdg = process.env.XDG_DATA_HOME?.trim();
  if (xdg) {
    dirs.push(path.join(xdg, "opencode-console"));
  }
  dirs.push(path.join(HOME, ".local", "share", "opencode-console"));
  return [...new Set(dirs)];
}

function findConsoleCli() {
  const candidates = [
    process.env.OPENCODE_CONSOLE_CLI,
    ...candidateConsoleDirs().map((dir) => path.join(dir, "cli", "index.js")),
  ].filter(Boolean);
  return candidates.find((candidate) => existsSync(candidate));
}

function readConsoleCredential() {
  const candidates = candidateConsoleDirs().map((dir) =>
    path.join(dir, "credential.json"),
  );
  const file = candidates.find((candidate) => existsSync(candidate));
  if (!file) {
    throw new Error("未找到 OpenCode Console 登录信息");
  }
  const credential = JSON.parse(readFileSync(file, "utf8"));
  if (!credential?.server || !credential?.orgID) {
    throw new Error("OpenCode Console 登录信息不完整");
  }
  return credential;
}

function readConsoleToken(credential) {
  try {
    const cli = findConsoleCli();
    const command = cli ? process.execPath : "npx";
    const args = cli ? [cli, "token"] : ["-y", "@opencode/console", "token"];
    const token = execFileSync(command, args, {
      encoding: "utf8",
      timeout: 20_000,
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
    if (token !== "" && !token.includes("\n")) {
      return token;
    }
  } catch {
    // Fall back to the stored access token if it has not expired.
  }
  if (
    typeof credential.access === "string" &&
    credential.access !== "" &&
    (typeof credential.expires !== "number" ||
      credential.expires > Date.now() + 60_000)
  ) {
    return credential.access;
  }
  throw new Error("无法获取可用的 OpenCode Console 令牌");
}

async function fetchGoUsage() {
  try {
    const credential = readConsoleCredential();
    const token = readConsoleToken(credential);
    const origin = new URL(credential.server).origin;
    const response = await fetch(new URL("/zen/go/v1/usage", origin), {
      method: "GET",
      headers: {
        authorization: `Bearer ${token}`,
        "x-opencode-org-id": credential.orgID,
        "user-agent": "opencode-console/0.1.18",
        accept: "application/json",
      },
      redirect: "error",
      signal: AbortSignal.timeout(12_000),
    });
    if (!response.ok) {
      throw new Error(`OpenCode Console HTTP ${response.status}`);
    }
    const payload = await response.json();
    const rawUsage = payload?.usage;
    if (!rawUsage || typeof rawUsage !== "object") {
      throw new Error("OpenCode Console 返回了无法识别的用量格式");
    }
    const windows = ["rolling", "weekly", "monthly"].map((key) => {
      const raw = rawUsage[key] ?? {};
      const percent =
        typeof raw.percent === "number" && Number.isFinite(raw.percent)
          ? Math.max(0, Math.min(100, raw.percent))
          : null;
      const status = typeof raw.status === "string" ? raw.status : "unknown";
      return {
        key,
        label: WINDOW_LABELS[key] ?? key,
        percent,
        status,
        statusLabel: STATUS_LABELS[status] ?? status,
        resetsAt: raw.resetsAt,
        resetsAtLabel: intlDateTime(raw.resetsAt),
      };
    });
    return {
      ok: true,
      workspace:
        typeof credential.orgName === "string" ? credential.orgName : undefined,
      usageURL: `${origin}/console/${credential.orgID}/activity/overview`,
      windows,
    };
  } catch (error) {
    return {
      ok: false,
      error: error instanceof Error ? error.message : String(error),
    };
  }
}

function safeTokenCount(value) {
  return typeof value === "number" &&
    Number.isFinite(value) &&
    value >= 0
    ? value
    : 0;
}

function computeTodayTokens(now) {
  const today = localDateKey(now);
  const codexHome =
    process.env.CODEX_HOME?.trim() || path.join(HOME, ".codex");
  const year = String(now.getFullYear());
  const month = String(now.getMonth() + 1).padStart(2, "0");
  const day = String(now.getDate()).padStart(2, "0");
  const sessionDir = path.join(codexHome, "sessions", year, month, day);
  const totals = {
    date: today,
    scope: "opencode-go",
    source: "Codex 本机会话日志",
    requests: 0,
    turns: 0,
    inputTokens: 0,
    cachedInputTokens: 0,
    cacheWriteInputTokens: 0,
    outputTokens: 0,
    reasoningOutputTokens: 0,
    totalTokens: 0,
  };

  if (!existsSync(sessionDir)) {
    return totals;
  }

  const seenResponses = new Set();
  const seenTurns = new Set();
  let files;
  try {
    files = readdirSync(sessionDir)
      .filter((name) => name.endsWith(".jsonl"))
      .sort();
  } catch {
    return totals;
  }

  for (const filename of files) {
    let content;
    try {
      content = readFileSync(path.join(sessionDir, filename), "utf8");
    } catch {
      continue;
    }
    for (const line of content.split("\n")) {
      if (!line.includes('"token_usage_record"')) {
        continue;
      }
      let record;
      try {
        record = JSON.parse(line);
      } catch {
        continue;
      }
      if (record?.type !== "token_usage_record") {
        continue;
      }
      const timestamp = new Date(record.timestamp ?? "");
      if (
        Number.isNaN(timestamp.getTime()) ||
        localDateKey(timestamp) !== today
      ) {
        continue;
      }
      const payload = record.payload ?? {};
      const model = typeof payload.model === "string" ? payload.model : "";
      if (!model.startsWith("opencode-go/")) {
        continue;
      }
      const responseId =
        typeof payload.response_id === "string" ? payload.response_id : "";
      if (responseId !== "") {
        if (seenResponses.has(responseId)) {
          continue;
        }
        seenResponses.add(responseId);
      }
      if (typeof payload.turn_id === "string" && payload.turn_id !== "") {
        seenTurns.add(payload.turn_id);
      }
      const usage = payload.usage ?? {};
      const inputTokens = safeTokenCount(usage.input_tokens);
      const outputTokens = safeTokenCount(usage.output_tokens);
      const totalTokens =
        typeof usage.total_tokens === "number" &&
        Number.isFinite(usage.total_tokens) &&
        usage.total_tokens >= 0
          ? usage.total_tokens
          : inputTokens + outputTokens;
      totals.requests += 1;
      totals.inputTokens += inputTokens;
      totals.cachedInputTokens += safeTokenCount(
        usage.cached_input_tokens,
      );
      totals.cacheWriteInputTokens += safeTokenCount(
        usage.cache_write_input_tokens,
      );
      totals.outputTokens += outputTokens;
      totals.reasoningOutputTokens += safeTokenCount(
        usage.reasoning_output_tokens,
      );
      totals.totalTokens += totalTokens;
    }
  }
  totals.turns = seenTurns.size;
  return totals;
}

const now = new Date();
const result = {
  ok: true,
  updatedAt: now.toISOString(),
  updatedAtLabel: new Intl.DateTimeFormat("zh-CN", {
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hour12: false,
  }).format(now),
  go: await fetchGoUsage(),
  tokensToday: computeTodayTokens(now),
};
process.stdout.write(`${JSON.stringify(result)}\n`);
