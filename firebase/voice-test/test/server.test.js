"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const express = require("express");
const { Client } = require("@modelcontextprotocol/sdk/client/index.js");
const { StreamableHTTPClientTransport } = require("@modelcontextprotocol/sdk/client/streamableHttp.js");
const { handle, whereIs } = require("../server");

test("a real MCP client can list and call the tools", async () => {
  const app = express().use(express.json()).all("/mcp", handle);
  const http = await new Promise((r) => { const s = app.listen(0, "127.0.0.1", () => r(s)); });
  const url = `http://127.0.0.1:${http.address().port}/mcp`;
  const client = new Client({ name: "test", version: "1" });
  try {
    await client.connect(new StreamableHTTPClientTransport(new URL(url)));
    const { tools } = await client.listTools();
    assert.deepEqual(tools.map((t) => t.name).sort(), ["where_is", "who_is_sharing"]);
    for (const t of tools) {
      assert.equal(t.annotations.readOnlyHint, true);
      assert.equal(t.annotations.destructiveHint, false);
      assert.equal(t.annotations.openWorldHint, false);
    }
    const said = async (name, args) => (await client.callTool({ name, arguments: args })).content[0].text;
    assert.match(await said("who_is_sharing", {}), /Testy and Sample Sam/);
    assert.match(await said("where_is", { name: "testy" }), /Royal Oak/);
    assert.equal((await fetch(url)).status, 405);
  } finally {
    await client.close();
    http.close();
  }
});

test("names are matched as spoken, and unknown ones give nothing away", () => {
  assert.match(whereIs("Sam?"), /Detroit Zoo/);
  assert.match(whereIs("Michael"), /Nobody by that name is sharing/);
  assert.match(whereIs("!!"), /Nobody by that name is sharing/);
});

test("it has no way to reach real people", () => {
  for (const f of ["index.js", "server.js"]) {
    assert.doesNotMatch(fs.readFileSync(path.join(__dirname, "..", f), "utf8"), /firebase-admin|firebase-functions\/v2\/database/);
  }
});
