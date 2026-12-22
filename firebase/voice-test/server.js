"use strict";

/**
 * A test of one thing: can ChatGPT voice call a plugin someone added themselves?
 *
 * The people here are made up. This server never connects to Convoy's database, takes no sign-in
 * and must stay that way: real locations need the design in the assessment (sign-in through the
 * Convoy app, the sharer's own switch, a live check of the share on every question).
 */

const { McpServer } = require("@modelcontextprotocol/sdk/server/mcp.js");
const { StreamableHTTPServerTransport } = require("@modelcontextprotocol/sdk/server/streamableHttp.js");
const { z } = require("zod");

const PEOPLE = [
  { name: "Testy", area: "near downtown Royal Oak, Michigan", minutesAgo: 1 },
  { name: "Sample Sam", area: "near the Detroit Zoo", minutesAgo: 6 },
];

const ago = (m) => (m < 2 ? "just now" : `${m} minutes ago`);
const plain = (s) => s.toLowerCase().replace(/[^\p{L}\p{N} ]/gu, "").trim();

const NOTE = "This is a test with made-up people.";

function whoIsSharing() {
  return `${NOTE} Sharing with you: ${PEOPLE.map((p) => p.name).join(" and ")}.`;
}

/** The same answer for someone who isn't sharing and someone who doesn't exist. */
function whereIs(name) {
  const wanted = plain(name);
  const p = wanted && PEOPLE.find((x) => plain(x.name) === wanted || plain(x.name).split(" ").includes(wanted));
  return p ? `${NOTE} ${p.name} is ${p.area}, updated ${ago(p.minutesAgo)}.` : `${NOTE} Nobody by that name is sharing with you.`;
}

const readOnly = { readOnlyHint: true, destructiveHint: false, openWorldHint: false, idempotentHint: true };
const text = (t) => ({ content: [{ type: "text", text: t }] });

function makeServer() {
  const server = new McpServer({ name: "Convoy test", version: "0.1.0" });
  server.registerTool("who_is_sharing", {
    title: "Who's sharing with me",
    description: "Lists the people who are sharing their location with the user in Convoy.",
    inputSchema: {},
    annotations: readOnly,
  }, async () => text(whoIsSharing()));
  server.registerTool("where_is", {
    title: "Where someone is",
    description: "Says roughly where one person who shares with the user in Convoy is, and how recent that is. "
      + "Use it when the user asks where a friend or family member is.",
    inputSchema: { name: z.string().min(1).max(40).describe("The person's first name, as the user said it") },
    annotations: readOnly,
  }, async ({ name }) => text(whereIs(name)));
  return server;
}

/** One request, one server: nothing is kept between calls. */
async function handle(req, res) {
  if (req.method !== "POST") {
    res.set("Allow", "POST").status(405).json({ jsonrpc: "2.0", error: { code: -32000, message: "Use POST." }, id: null });
    return;
  }
  const server = makeServer();
  const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  res.on("close", () => { transport.close(); server.close(); });
  await server.connect(transport);
  await transport.handleRequest(req, res, req.body);
}

module.exports = { handle, whereIs, whoIsSharing };
