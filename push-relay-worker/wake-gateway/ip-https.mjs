// Workers' global fetch requires a DNS hostname. The operator's existing
// IPv4 listener has a publicly trusted IP SAN. Use the runtime's verified TLS
// socket directly, without a DNS alias, a custom trust store or plaintext.
const encoder = new TextEncoder();
const maxHeader = 8192;
const maxBody = 16 * 1024;

export async function requestIP(connect, origin, path, {method, body, signal}) {
  const {hostname, port, protocol} = new URL(origin);
  if (!connect || protocol !== "https:" || port || !/^\d+(?:\.\d+){3}$/.test(hostname) ||
      !/^\/v1\/wake\/(?:healthz|enroll|revoke|deliver)$/.test(path) ||
      !["GET", "POST"].includes(method)) throw new Error("invalid wake destination");
  signal.throwIfAborted();
  // Send exactly one request per connection. HTTP/1.0 lets the upstream
  // delimit a JSON response by Content-Length or EOF, never chunked encoding.
  const payload = body ? encoder.encode(body) : null;
  if (payload && payload.length > maxBody) throw new RangeError();
  const fields = [
    method + " " + path + " HTTP/1.0", "Host: " + hostname,
    "Accept: application/json", "Connection: close",
  ];
  if (payload) fields.push("Content-Type: application/json", "Content-Length: " + payload.length);
  const socket = connect({hostname, port:443}, {secureTransport:"on"});
  socket.closed.catch(() => {});
  const close = () => { void socket.close().catch(() => {}); };
  signal.addEventListener("abort", close, {once:true});
  try {
    await socket.opened;
    signal.throwIfAborted();
    const writer = socket.writable.getWriter();
    try {
      await writer.write(encoder.encode(fields.join("\r\n") + "\r\n\r\n"));
      if (payload) await writer.write(payload);
    } finally {
      writer.releaseLock();
    }
    const buffer = new Uint8Array(maxHeader + maxBody);
    let size = 0;
    for await (const part of socket.readable) {
      if (size + part.length > buffer.length) throw new RangeError();
      buffer.set(part, size);
      size += part.length;
    }
    signal.throwIfAborted();
    return parseReply(buffer.subarray(0, size));
  } finally {
    signal.removeEventListener("abort", close);
    close();
  }
}

function parseReply(bytes) {
  const head = new TextDecoder("ascii").decode(bytes.subarray(0, maxHeader));
  const end = head.indexOf("\r\n\r\n");
  if (end < 0) throw new Error("incomplete wake headers");
  const lines = head.slice(0, end).split("\r\n");
  const match = /^HTTP\/1\.[01] ([2-5]\d\d)(?: |$)/.exec(lines.shift());
  if (!match) throw new Error("invalid wake status");
  const status = Number(match[1]);
  const headers = new Headers();
  for (const line of lines) {
    const split = line.indexOf(":");
    if (split <= 0) throw new Error("invalid wake header");
    headers.append(line.slice(0, split), line.slice(split + 1).trim());
  }
  const payload = bytes.subarray(end + 4);
  if (headers.has("transfer-encoding") || headers.has("content-encoding") ||
      payload.length > maxBody || (headers.has("content-length") &&
      headers.get("content-length") !== String(payload.length))) throw new Error("invalid wake framing");
  // Keep status for rate limits and upstream errors. Never pass arbitrary
  // upstream headers, redirects or error pages through to the client.
  return new Response(status >= 300 ? null : payload, {
    status, headers:{"content-type":headers.get("content-type") || ""},
  });
}
