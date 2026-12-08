#!/usr/bin/env node
// Regression checks for startDirectDownload Hubcap error handling,
// out-of-scope status fix in .catch(), and dynamic sourceName forwarding.

const fs = require("fs");
const source = fs.readFileSync("plugin/public/luatools.js", "utf8");

let failures = 0;
function check(name, cond) {
  if (cond) console.log("ok   " + name);
  else {
    console.log("FAIL " + name);
    failures++;
  }
}

check(
  "H1 startDirectDownload handles GetHubcapStats errorType === 'rejected'",
  source.includes('res.errorType === "rejected"') &&
    source.includes('res.detail === "API key not found or expired"'),
);

check(
  "H2 startDirectDownload handles GetHubcapStats HTTP 429 rate-limit status",
  source.includes("res.status === 429") &&
    source.includes('res.status === 429 ? "rate_limited" : "daily_limit"'),
);

check(
  "H3 startDirectDownload .catch() queries .luatools-overlay .luatools-status safely",
  source.includes(
    'const statusEl = document.querySelector(".luatools-overlay .luatools-status");',
  ) && !source.includes('if (status) status.textContent = lt("Error: {error}")'),
);

check(
  "H4 StartAddViaLuaToolsSource forwards dynamic sourceName || name",
  source.includes("sourceName: source.sourceName || source.name"),
);

process.exitCode = failures ? 1 : 0;
