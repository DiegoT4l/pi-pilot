/**
 * pi-pilot watchdog: stops a worker that is going in circles and makes it ask for help.
 *
 * The launcher loads this extension into every worker turn (unless `--limits off`) and passes the
 * limits through the environment. Three signals are watched per turn:
 *   - elapsed time            (PI_PILOT_WATCHDOG_WARN_MS / _CUT_MS)
 *   - one call failing again  (PI_PILOT_WATCHDOG_REPEAT_WARN / _REPEAT_CUT, same tool + same args)
 *   - tool calls in the turn  (PI_PILOT_WATCHDOG_CALLS_WARN / _CALLS_CUT)
 * On the first warn threshold it steers one message: stop, report, ask. On a cut threshold the
 * worker's tools are deactivated (and any call that still arrives is blocked), so the model can only
 * write its final response; after a few blocked calls the run is terminated. The launcher's own
 * timer kills the process as a last resort. PI_PILOT_WATCHDOG_TOOLS (the role's tool list) is
 * re-activated at the start of every turn, because the session outlives a cut.
 * Events are appended as JSON lines to PI_PILOT_WATCHDOG_LOG for the run summary.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { appendFileSync } from "node:fs";

export interface WatchdogConfig {
  warnMs: number;
  cutMs: number;
  repeatWarn: number;
  repeatCut: number;
  callsWarn: number;
  callsCut: number;
  blockedBeforeTerminate: number;
}

export interface WatchdogEvent {
  event: "warn" | "cut" | "blocked" | "terminate";
  reason: string;
  elapsedMs: number;
  calls: number;
}

export interface CallDecision {
  block?: string;
  terminate?: boolean;
}

const MESSAGE_TYPE = "pi-pilot-watchdog";

function positiveInt(value: string | undefined, fallback: number): number {
  if (value === undefined || value === "") return fallback;
  const n = Number(value);
  return Number.isInteger(n) && n > 0 ? n : fallback;
}

/** Reads the limits from the environment; returns null when the watchdog is not configured. */
export function configFromEnv(env: Record<string, string | undefined>): WatchdogConfig | null {
  const warnMs = positiveInt(env.PI_PILOT_WATCHDOG_WARN_MS, 0);
  const cutMs = positiveInt(env.PI_PILOT_WATCHDOG_CUT_MS, 0);
  if (warnMs === 0 || cutMs === 0) return null;
  return {
    warnMs,
    cutMs,
    repeatWarn: positiveInt(env.PI_PILOT_WATCHDOG_REPEAT_WARN, 3),
    repeatCut: positiveInt(env.PI_PILOT_WATCHDOG_REPEAT_CUT, 5),
    callsWarn: positiveInt(env.PI_PILOT_WATCHDOG_CALLS_WARN, 60),
    callsCut: positiveInt(env.PI_PILOT_WATCHDOG_CALLS_CUT, 80),
    blockedBeforeTerminate: positiveInt(env.PI_PILOT_WATCHDOG_BLOCKED_MAX, 3),
  };
}

function minutes(ms: number): string {
  const s = Math.round(ms / 1000);
  return s % 60 === 0 ? `${s / 60} min` : `${s} s`;
}

/** Collapses whitespace so cosmetic reformatting does not hide a repeated call. */
export function callKey(toolName: string, args: unknown): string {
  const squash = (s: string) => s.replace(/\s+/g, " ").trim();
  const text =
    typeof args === "string"
      ? squash(args)
      : JSON.stringify(args ?? {}, (_k, v) => (typeof v === "string" ? squash(v) : v));
  return `${toolName} ${text}`;
}

function shortCall(key: string): string {
  return key.length > 160 ? `${key.slice(0, 157)}...` : key;
}

/** Pure state machine: no timers, no I/O. The extension wires it to Pi events. */
export class Watchdog {
  private readonly cfg: WatchdogConfig;
  private readonly now: () => number;
  private readonly startedAt: number;
  private calls = 0;
  private blocked = 0;
  private warned = false;
  private cutReason: string | null = null;
  private readonly pending = new Map<string, string>();
  private readonly failures = new Map<string, number>();
  readonly events: WatchdogEvent[] = [];

  // No parameter properties: the file must also load with Node's strip-only TypeScript support.
  constructor(cfg: WatchdogConfig, now: () => number = Date.now) {
    this.cfg = cfg;
    this.now = now;
    this.startedAt = now();
  }

  get isCut(): boolean {
    return this.cutReason !== null;
  }

  private elapsed(): number {
    return this.now() - this.startedAt;
  }

  private record(event: WatchdogEvent["event"], reason: string): void {
    this.events.push({ event, reason, elapsedMs: this.elapsed(), calls: this.calls });
  }

  /** Returns the steering message to send, or null. Fires at most once per turn. */
  private warn(reason: string): string | null {
    if (this.warned || this.isCut) return null;
    this.warned = true;
    this.record("warn", reason);
    return [
      `[pi-pilot watchdog] ${reason}. You appear to be going in circles.`,
      "Stop iterating now: do not try more variants. If you are only running the final required",
      "checks of work that is already done, finish them; otherwise stop immediately.",
      "Write your final response in the worker contract format: what is done, what is missing, the",
      "exact command and error that keeps failing, what you already tried, and numbered questions",
      'under "Questions / failures". The orchestrator will answer in the next turn.',
      `Tool calls will be blocked after ${minutes(this.cfg.cutMs)} in this turn.`,
    ].join(" ");
  }

  private cut(reason: string): void {
    if (this.isCut) return;
    this.cutReason = reason;
    this.record("cut", reason);
  }

  private cutNoticed = false;

  /** Once after a cut: the message telling the model its tools are gone. */
  takeCutNotice(): string | null {
    if (!this.isCut || this.cutNoticed) return null;
    this.cutNoticed = true;
    return [
      `[pi-pilot watchdog] Stop: ${this.cutReason}. Your tools are now disabled for this turn.`,
      "Write your final response now, in the worker contract format: what is done, what is missing,",
      'the exact command and error that kept failing, what you tried, and numbered questions under',
      '"Questions / failures". The orchestrator will answer in the next turn.',
    ].join(" ");
  }

  /** Periodic check; returns a steering message or null. */
  tick(): string | null {
    const e = this.elapsed();
    if (e >= this.cfg.cutMs) this.cut(`turn reached the ${minutes(this.cfg.cutMs)} limit`);
    if (e >= this.cfg.warnMs) return this.warn(`This turn has run ${minutes(this.cfg.warnMs)}`);
    return null;
  }

  /** Before a tool runs. A block decision means the call must not execute. */
  onCall(toolCallId: string, toolName: string, args: unknown): CallDecision {
    this.tick();
    if (this.isCut) {
      this.blocked += 1;
      const terminate = this.blocked > this.cfg.blockedBeforeTerminate;
      this.record(terminate ? "terminate" : "blocked", `${toolName} blocked (${this.cutReason})`);
      return {
        block:
          `pi-pilot watchdog: ${this.cutReason}; no more tool calls in this turn. Write your final ` +
          'response now: what is done, what is missing, and your questions under "Questions / failures".',
        terminate,
      };
    }
    this.calls += 1;
    this.pending.set(toolCallId, callKey(toolName, args));
    if (this.calls >= this.cfg.callsCut) this.cut(`${this.calls} tool calls in this turn`);
    return {};
  }

  /** After a tool finished; returns a steering message or null. */
  onResult(toolCallId: string, isError: boolean): string | null {
    const key = this.pending.get(toolCallId);
    this.pending.delete(toolCallId);
    if (key !== undefined) {
      if (isError) {
        const n = (this.failures.get(key) ?? 0) + 1;
        this.failures.set(key, n);
        if (n >= this.cfg.repeatCut) this.cut(`the same call failed ${n} times: ${shortCall(key)}`);
        else if (n >= this.cfg.repeatWarn) {
          const msg = this.warn(`The same call has failed ${n} times: ${shortCall(key)}`);
          if (msg) return msg;
        }
      } else {
        this.failures.delete(key);
      }
    }
    if (this.calls >= this.cfg.callsWarn) {
      const msg = this.warn(`This turn has made ${this.calls} tool calls`);
      if (msg) return msg;
    }
    return this.tick();
  }
}

export default function (pi: ExtensionAPI) {
  const cfg = configFromEnv(process.env);
  if (!cfg) return;
  const logPath = process.env.PI_PILOT_WATCHDOG_LOG;
  const dog = new Watchdog(cfg);
  let logged = 0;

  const flush = () => {
    if (!logPath) return;
    for (; logged < dog.events.length; logged++) {
      try {
        appendFileSync(logPath, `${JSON.stringify(dog.events[logged])}\n`);
      } catch {
        // the summary loses a line; the worker must not fail because of it
      }
    }
  };
  const roleTools = (process.env.PI_PILOT_WATCHDOG_TOOLS ?? "")
    .split(",")
    .map((t) => t.trim())
    .filter((t) => t.length > 0);

  const send = (text: string) =>
    pi.sendMessage({ customType: MESSAGE_TYPE, content: text, display: true }, { deliverAs: "steer" });
  // After every check: log, steer a pending warning, and on a cut take the tools away once.
  const after = (warning: string | null) => {
    flush();
    if (warning) send(warning);
    const notice = dog.takeCutNotice();
    if (notice) {
      try {
        pi.setActiveTools([]);
      } catch {
        // blocking in tool_call still holds the line
      }
      send(notice);
    }
  };

  const timer = setInterval(() => after(dog.tick()), 10_000);
  timer.unref?.();

  pi.on("session_start", async () => {
    // A resumed session may still carry the empty tool set of a cut turn.
    if (roleTools.length > 0) pi.setActiveTools(roleTools);
  });

  pi.on("tool_call", async (event) => {
    const decision = dog.onCall(event.toolCallId, event.toolName, event.input);
    after(null);
    if (decision.block) return { block: true, reason: decision.block, terminate: decision.terminate };
    return undefined;
  });

  pi.on("tool_execution_end", async (event) => {
    after(dog.onResult(event.toolCallId, event.isError === true));
  });

  pi.on("session_shutdown", async () => {
    clearInterval(timer);
    flush();
  });
}
