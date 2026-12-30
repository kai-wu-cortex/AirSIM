// Only local workerd sockets. No network access, device credentials or calls.
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";

const { Miniflare, convertV4MiniflareOptions } = await import("miniflare");
const root = process.argv[2];
const options = {
  modulesRoot: root,
  modules: ["index.mjs", ...readdirSync(root).filter(f => f.endsWith(".mjs") && f !== "index.mjs")]
    .map(f => ({ type: "ESModule", path: join(root, f) })),
  compatibilityDate: "2026-08-20",
  durableObjects: { MEDIA: { className: "CallMediaSession", useSQLite: true } },
};
const runtime = new Miniflare(convertV4MiniflareOptions ? convertV4MiniflareOptions(options) : options);
const sockets = [];

async function waitFor(done) {
  for (let retry = 0; retry < 600; retry++) {
    if (done()) return;
    await pause(10);
  }
  assert.fail("local workerd timeout");
}

try {
  const { MEDIA } = await runtime.getBindings();
  const id = randomUUID();
  const session = MEDIA.get(MEDIA.idFromName(id));
  async function connect(role) {
    const response = await session.fetch("https://internal/session", {
      headers: { upgrade: "websocket", "x-airsim-role": role, "x-airsim-call-id": "synthetic",
        "x-airsim-call-uuid": id, "x-airsim-generation": "1" },
    });
    assert.equal(response.status, 101);
    const socket = response.webSocket;
    const packets = [], controls = [];
    socket.addEventListener("message", ({ data }) => {
      if (typeof data === "string") controls.push(JSON.parse(data));
      else packets.push(Buffer.from(data));
    });
    socket.accept();
    sockets.push(socket);
    return { socket, packets, controls };
  }
  const agent = await connect("agent");
  const phone = await connect("iphone");
  phone.socket.send(JSON.stringify({ action: "answer" }));
  await waitFor(() => agent.controls.some(m => m.action === "answer"));
  for (const name of readdirSync(".").filter(f => /^swift-\d+-\d+$/.test(f))) {
    const maximum = Number(name.split("-")[2]);
    const active = { status: "active", call_id: "synthetic", call_uuid: id, generation: 1 };
    if (maximum > 1) active.uplink_bundle_frames = maximum;
    phone.controls.length = 0;
    agent.socket.send(JSON.stringify(active));
    await waitFor(() => phone.controls.some(m => m.status === "active"));
    assert.deepEqual(phone.controls.find(m => m.status === "active"), active);
    const entries = readFileSync(name, "utf8").trim().split("\n").map(line => line.split(" "));
    for (const [i, [, payload]] of entries.entries()) {
      phone.socket.send(Buffer.from(payload, "base64"));
      if (i % 50 === 49) await waitFor(() => agent.packets.length === i + 1);
    }
    await waitFor(() => agent.packets.length === entries.length);
    const output = agent.packets.map((packet, i) => {
      const [ms, expected] = entries[i];
      const actual = packet.toString("base64");
      assert.ok(actual === expected, "Relay changed packet order or content");
      return ms + " " + actual;
    });
    writeFileSync(name.replace("swift", "android"), output.join("\n") + "\n");
    agent.packets.length = 0;
  }
} finally {
  for (const socket of sockets) socket.close(1000, "done");
  await runtime.dispose();
}
