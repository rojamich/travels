#!/usr/bin/env node
/*
 * check_storage_guard.cjs — the safety net must not fill the disk it lives on
 * ===========================================================================
 * WHY THIS EXISTS
 *     On 2026-10-01 she could not log in:
 *
 *       Failed to execute setItem on Storage:
 *       Setting the value of gotrue.user exceeded the quota.
 *
 *     Her password was fine. localStorage was full of the editor autosave
 *     history — thirty complete copies of every post she had touched in a
 *     fortnight — so gotrue had nowhere to put the session and there was no
 *     way into the editor at all. The cure had become the disease.
 *
 * WHAT IT CHECKS
 *     - that eviction takes space from the posts she is NOT working on
 *       before the one she is, which is the opposite of what the old code did
 *     - that the total fits however many posts she opens: the current one
 *       keeps depth, and posts touched longest ago go first, whole if need be
 *     - that the body's screen markup, which nothing reads, is not kept
 *       where Decap's own data is
 *     - that the newest version of anything is never the one thrown away
 *     - that nothing outside the safety net is ever touched, gotrue least
 *       of all
 *     - that a full disk is told apart from a wrong password, so a real
 *       login failure is not met with silent deletion
 *     - that storage refusing to answer at all (private mode) breaks nothing
 *
 *     Run against assets/js/storage-guard.js as it is on disk.
 *
 * USAGE
 *     node scripts/check_storage_guard.cjs
 *
 * Exit codes: 0 = every check passed, 1 = something is wrong.
 */
const fs = require("node:fs");
const assert = require("node:assert");

const SRC = fs.readFileSync(process.argv[2] || require("path").join(__dirname, "..", "assets", "js", "storage-guard.js"), "utf8");

function store(obj, cap) {
  const data = Object.assign({}, obj);
  const used = () => Object.keys(data).reduce((n, k) => n + k.length + data[k].length, 0);
  const api = {
    getItem: (k) => (k in data ? data[k] : null),
    removeItem: (k) => { delete data[k]; },
    setItem: (k, v) => {
      v = String(v);
      const after = used() - (k in data ? k.length + data[k].length : 0) + k.length + v.length;
      if (cap && after > cap) {
        const e = new Error("Setting the value of '" + k + "' exceeded the quota.");
        e.name = "QuotaExceededError";
        throw e;
      }
      data[k] = v;
    }
  };
  // Object.keys(localStorage) must see only the data keys.
  const proxy = new Proxy(api, {
    ownKeys: () => Object.keys(data),
    getOwnPropertyDescriptor: () => ({ enumerable: true, configurable: true })
  });
  return { proxy, data, used };
}

function load(st) {
  const w = { localStorage: st.proxy, console: { log() {}, warn() {}, error() {} } };
  new Function("window", "console", SRC)(w, w.console);
  return w.__STORAGE_GUARD;
}

const ver = (ts, chars) => ({ ts, fields: [{ label: "Body", value: "x".repeat(chars) }] });
const hist = (n, base, chars) =>
  JSON.stringify(Array.from({ length: n }, (_, i) => ver(base + i * 1000, chars)));

// ------------------------------------------------------------------ 1
{
  const st = store({
    "editor-form:posts:new": hist(30, 1_000_000, 30000),
    "editor-form:posts:older": hist(30, 500_000, 30000),
    "editor-snapshot:editor-0": "y".repeat(100000),
    "gotrue.user": "{}"
  });
  const g = load(st);
  const before = g.usage();
  g.evict("editor-form:posts:new");

  assert.ok(before > g.BUDGET, "started over budget");
  assert.ok(g.usage() <= g.BUDGET, "ends under budget, got " + g.usage());
  assert.ok(!("editor-snapshot:editor-0" in st.data), "the dead store is gone");
  assert.ok("gotrue.user" in st.data, "the session key is never touched");

  const current = JSON.parse(st.data["editor-form:posts:new"]);
  const other = JSON.parse(st.data["editor-form:posts:older"]);
  assert.ok(current.length >= 8, "the post she is in keeps depth: " + current.length);
  assert.ok(other.length >= 2, "others keep something: " + other.length);
  assert.ok(current.length > other.length, "and she keeps more than they do");
  // Newest must survive; oldest are the ones to go.
  assert.equal(current[current.length - 1].ts, 1_000_000 + 29000, "newest version kept");
  console.log("ok  1  evicts across posts, protects the one she is in" +
              "  (current " + current.length + ", other " + other.length + ")");
}

// ------------------------------------------------------------------ 2
// The emergency keeps one good copy of one post and gives back the rest:
// the post she is in, or from the login page the one she touched last.
{
  const st = store({
    "editor-form:posts:a": hist(30, 1000, 30000),
    "editor-form:posts:b": hist(30, 2000, 30000),
    "gotrue.user": "{}"
  });
  const g = load(st);
  const freed = g.freeSpaceNow();
  assert.ok(freed > 1_000_000, "frees over a megabyte in the emergency");
  const b = JSON.parse(st.data["editor-form:posts:b"]);
  assert.equal(b.length, 1, "the post touched last keeps one version");
  assert.equal(b[0].ts, 2000 + 29000, "and it is the newest");
  assert.ok(!("editor-form:posts:a" in st.data), "the other gives its room back");
  assert.ok("gotrue.user" in st.data);

  const st2 = store({
    "editor-form:posts:a": hist(30, 1000, 30000),
    "editor-form:posts:b": hist(30, 2000, 30000)
  });
  load(st2).freeSpaceNow("editor-form:posts:a");
  assert.equal(JSON.parse(st2.data["editor-form:posts:a"]).length, 1, "the post she is in keeps one");
  assert.ok(!("editor-form:posts:b" in st2.data), "even over one touched later");
  console.log("ok  2  emergency frees hard but keeps the one post that matters");
}

// ------------------------------------------------------------------ 3
{
  const st = store({ "editor-form:posts:junk": "{not json", "gotrue.user": "{}" });
  const g = load(st);
  g.evict(null);
  assert.ok(!("editor-form:posts:junk" in st.data), "unreadable history is dropped");
  assert.ok("gotrue.user" in st.data);
  console.log("ok  3  an unreadable history is not left to rot");
}

// ------------------------------------------------------------------ 4
{
  const st = store({ "gotrue.user": "{}", "upkeep-set-aside": "{}" });
  const g = load(st);
  assert.equal(g.evict(null), 0, "nothing of ours, nothing to free");
  assert.deepEqual(Object.keys(st.data).sort(), ["gotrue.user", "upkeep-set-aside"]);
  console.log("ok  4  leaves a tidy store completely alone");
}

// ------------------------------------------------------------------ 5
{
  const g = load(store({}));
  const q = new Error("Setting the value of 'gotrue.user' exceeded the quota.");
  q.name = "QuotaExceededError";
  assert.equal(g.isQuotaError(q), true, "Chrome's wording");
  assert.equal(g.isQuotaError({ name: "NS_ERROR_DOM_QUOTA_REACHED" }), true, "Firefox's");
  assert.equal(g.isQuotaError(new Error("Invalid email or password")), false, "a real login failure");
  assert.equal(g.isQuotaError(new Error("Failed to fetch")), false, "a network blip");
  assert.equal(g.isQuotaError(null), false);
  console.log("ok  5  tells a full disk from a wrong password");
}

// ------------------------------------------------------------------ 6
// localStorage throwing on every access (private mode) must not break it.
{
  const hostile = new Proxy({}, {
    get() { throw new Error("denied"); },
    ownKeys() { throw new Error("denied"); }
  });
  const w = { localStorage: hostile, console: { log() {}, warn() {}, error() {} } };
  new Function("window", "console", SRC)(w, w.console);
  const g = w.__STORAGE_GUARD;
  assert.equal(g.usage(), 0);
  assert.equal(g.evict(null), 0);
  assert.equal(g.freeSpaceNow(), 0);
  console.log("ok  6  survives storage that refuses to answer");
}

// ------------------------------------------------------------------ 7
// 2026-12-26: "browser storage is full" while every save worked. Two versions
// of every post opened in a fortnight, sixty posts of old-post tidying, is no
// bound at all. The total must fit however many posts there are, the post
// she is in keeping its depth and the ones touched most recently surviving.
{
  const data = { "gotrue.user": "{}" };
  for (let i = 0; i < 60; i++) data["editor-form:posts:p" + i] = hist(2, 10_000 + i * 100_000, 40000);
  data["editor-form:posts:now"] = hist(10, 50_000_000, 40000);
  const st = store(data);
  const g = load(st);
  assert.ok(g.usage() > 4 * 1024 * 1024, "started near the browser's whole allowance");
  g.evict("editor-form:posts:now");
  assert.ok(g.usage() <= g.BUDGET, "ends under budget, got " + g.usage());
  assert.ok(JSON.parse(st.data["editor-form:posts:now"]).length >= 8, "the post she is in keeps depth");
  assert.ok("editor-form:posts:p59" in st.data, "the post touched most recently is kept");
  assert.ok(!("editor-form:posts:p0" in st.data), "the one touched longest ago goes");
  assert.ok("gotrue.user" in st.data);
  const kept = Object.keys(st.data).filter((k) => k.startsWith("editor-form:")).length;
  console.log("ok  7  however many posts, the total fits  (" + kept + " of 61 posts kept)");
}

// ------------------------------------------------------------------ 8
// The body's on-screen markup is read by nothing once Decap's data is there.
{
  const withData = (ts) => ({ ts, data: { title: "t", body: "words" },
    fields: [{ label: "Title", value: "t" }, { label: "Body", value: "words", html: "<div>" + "x".repeat(50000) + "</div>" }] });
  const screenOnly = { ts: 5, fields: [{ label: "Body", value: "words", html: "<b>words</b>" }] };
  const st = store({ "editor-form:posts:a": JSON.stringify([withData(1), withData(2), screenOnly]) });
  const g = load(st);
  const freed = g.slimAll();
  const h = JSON.parse(st.data["editor-form:posts:a"]);
  assert.ok(freed > 100000, "gives back the markup");
  assert.equal(h.length, 3, "keeps every version");
  assert.equal(h[0].fields[1].html, undefined, "drops it where the data is");
  assert.equal(h[0].fields[1].value, "words", "keeps the words");
  assert.deepEqual(h[0].data, { title: "t", body: "words" }, "keeps the data");
  assert.equal(h[2].fields[0].html, "<b>words</b>", "a screen-only version keeps its markup");
  assert.equal(g.slimAll(), 0, "and a second pass finds nothing to do");
  console.log("ok  8  drops the markup nothing reads, only where the data is");
}

// ------------------------------------------------------------------ 9
// The editor must write after evicting, not write back what it read before:
// the snapshot code in admin/index.html reads the history after evict().
{
  const html = fs.readFileSync(require("path").join(__dirname, "..", "admin", "index.html"), "utf8");
  const fn = html.slice(html.indexOf("function snapshotForm("), html.indexOf("function formHistories("));
  const reader = fn.slice(fn.indexOf("function withVersion()"), fn.indexOf("guard.evict(storageKey)"));
  assert.ok(/localStorage\.getItem\(storageKey\)/.test(reader), "withVersion() reads what is stored");
  assert.ok(!/getItem\(storageKey\)/.test(fn.replace(reader, "")), "and nothing else reads it");
  const ev = fn.indexOf("guard.evict(storageKey)");
  const rd = fn.indexOf("var history = withVersion()");
  assert.ok(ev > 0 && rd > ev, "the history is read after making room, so the trim sticks");
  const em = fn.indexOf("freeSpaceNow(storageKey)");
  assert.ok(fn.indexOf("history = withVersion()", em) > em, "and read again after the emergency");
  assert.ok(/freeSpaceNow\(storageKey\)/.test(fn), "the emergency keeps the post she is in");
  console.log("ok  9  a trim is not undone by the next snapshot");
}

console.log("\nstorage guard: all good");
