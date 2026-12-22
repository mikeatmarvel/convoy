"use strict";

const { onRequest } = require("firebase-functions/v2/https");
const { handle } = require("./server");

// Public on purpose: it only knows made-up people. See server.js.
exports.voicetest = onRequest({ maxInstances: 2, invoker: "public", timeoutSeconds: 30 }, handle);
