// Unit tests for extensions/pi-pilot-watchdog.ts (pure state machine, fake clock, no Pi).
// Needs a Node.js with TypeScript type stripping (22.18+ / 23.6+). Usage: node tests/watchdog-test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { Watchdog, callKey, configFromEnv } from "../extensions/pi-pilot-watchdog.ts";

const MIN = 60_000;
const cfg = {
  warnMs: 5 * MIN, cutMs: 10 * MIN, repeatWarn: 3, repeatCut: 5,
  callsWarn: 60, callsCut: 80, blockedBeforeTerminate: 3,
};

function clock() {
  let t = 1_000_000;
  return { now: () => t, advance: (ms) => { t += ms; } };
}

test("configFromEnv: unset limits disable the watchdog", () => {
  assert.equal(configFromEnv({}), null);
  assert.equal(configFromEnv({ PI_PILOT_WATCHDOG_WARN_MS: "300000" }), null);
});

test("configFromEnv: reads limits and defaults the rest", () => {
  const c = configFromEnv({ PI_PILOT_WATCHDOG_WARN_MS: "300000", PI_PILOT_WATCHDOG_CUT_MS: "600000" });
  assert.deepEqual(c, { ...cfg });
  const d = configFromEnv({ PI_PILOT_WATCHDOG_WARN_MS: "1", PI_PILOT_WATCHDOG_CUT_MS: "2", PI_PILOT_WATCHDOG_CALLS_WARN: "x" });
  assert.equal(d.callsWarn, 60);
});

test("callKey collapses whitespace", () => {
  assert.equal(callKey("bash", { command: "bun  test\n a" }), callKey("bash", { command: "bun test a" }));
});

test("time: no warning before the limit, one warning after it", () => {
  const c = clock();
  const w = new Watchdog(cfg, c.now);
  c.advance(4 * MIN);
  assert.equal(w.tick(), null);
  c.advance(1 * MIN);
  const msg = w.tick();
  assert.match(msg, /This turn has run 5 min/);
  assert.match(msg, /Questions \/ failures/);
  assert.match(msg, /blocked after 10 min/);
  assert.equal(w.tick(), null, "warns only once");
  assert.deepEqual(w.events.map((e) => e.event), ["warn"]);
});

test("time: tool calls are blocked after the cut, then terminated", () => {
  const c = clock();
  const w = new Watchdog(cfg, c.now);
  assert.deepEqual(w.onCall("a", "bash", { command: "ls" }), {});
  c.advance(10 * MIN);
  const d1 = w.onCall("b", "bash", { command: "ls" });
  assert.match(d1.block, /no more tool calls/);
  assert.equal(d1.terminate, false);
  w.onCall("c", "read", { path: "x" });
  w.onCall("d", "read", { path: "x" });
  const d4 = w.onCall("e", "read", { path: "x" });
  assert.equal(d4.terminate, true);
  assert.deepEqual(w.events.map((e) => e.event), ["cut", "blocked", "blocked", "blocked", "terminate"]);
});

test("cut notice: none before the cut, exactly once after it", () => {
  const c = clock();
  const w = new Watchdog(cfg, c.now);
  assert.equal(w.takeCutNotice(), null);
  c.advance(10 * MIN);
  w.tick();
  const n = w.takeCutNotice();
  assert.match(n, /tools are now disabled/);
  assert.match(n, /Questions \/ failures/);
  assert.equal(w.takeCutNotice(), null);
});

test("repeat: the same failing call warns at 3 and cuts at 5", () => {
  const w = new Watchdog(cfg, clock().now);
  const run = (id, ok) => { w.onCall(id, "bash", { command: "bun test x" }); return w.onResult(id, !ok); };
  assert.equal(run("1", false), null);
  assert.equal(run("2", false), null);
  assert.match(run("3", false), /same call has failed 3 times: bash/);
  assert.equal(run("4", false), null);
  assert.equal(w.isCut, false);
  run("5", false);
  assert.equal(w.isCut, true);
  assert.match(w.onCall("6", "bash", { command: "ls" }).block, /failed 5 times/);
});

test("repeat: a success resets the count; different calls do not add up", () => {
  const w = new Watchdog(cfg, clock().now);
  const run = (id, cmd, ok) => { w.onCall(id, "bash", { command: cmd }); return w.onResult(id, !ok); };
  run("1", "a", false); run("2", "a", false); run("3", "a", true);
  assert.equal(run("4", "a", false), null);
  run("5", "b", false); run("6", "c", false);
  assert.deepEqual(w.events, []);
});

test("calls: warns at 60 calls, cuts at 80", () => {
  const w = new Watchdog(cfg, clock().now);
  let msg = null;
  for (let i = 1; i <= 60; i++) { w.onCall(`${i}`, "read", { path: `f${i}` }); msg = w.onResult(`${i}`, false) ?? msg; }
  assert.match(msg, /made 60 tool calls/);
  for (let i = 61; i <= 80; i++) { w.onCall(`${i}`, "read", { path: `f${i}` }); w.onResult(`${i}`, false); }
  assert.equal(w.isCut, true);
  assert.ok(w.onCall("81", "read", { path: "z" }).block);
});
