// AI Code Deck relay.
//
// Lets a phone reach a Mac when the two are not on the same network. Each Mac
// has a room (a Durable Object named after its Mac id). The Mac keeps one
// WebSocket open to its room; each phone opens its own WebSocket to the same
// room. The relay passes bytes between them and nothing else: everything that
// crosses it is already end-to-end encrypted between the phone and the Mac
// (see RemoteKit's SecureChannel), so the relay cannot read or alter it
// without the Mac and phone noticing.
//
// Who may connect:
// - the Mac authenticates with a token derived from its private key. The first
//   Mac to use a room claims it; later connections must present the same token.
// - a phone authenticates with the relay key from the Mac's QR code. The Mac
//   tells the room which key to accept (as a hash) each time it connects.
//
// Mac-side framing (binary messages on the Mac's socket):
//   [1 byte type][4 bytes connection id, big-endian][payload]
//   type 1 = a phone connected, 2 = data, 3 = a connection closed.
// Phone-side: each binary message is one frame for the Mac, unchanged.

import { DurableObject } from "cloudflare:workers";

export interface Env {
  ROOMS: DurableObjectNamespace<Room>;
}

const OPEN = 1;
const DATA = 2;
const CLOSE = 3;

const ID_PATTERN = /^\/v1\/(mac|phone)\/([A-Za-z0-9-]{8,64})$/;

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/") {
      return new Response("AI Code Deck relay\n", { headers: { "content-type": "text/plain" } });
    }
    const match = url.pathname.match(ID_PATTERN);
    if (!match) return new Response("Not found\n", { status: 404 });
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected a WebSocket\n", { status: 426 });
    }
    const room = env.ROOMS.get(env.ROOMS.idFromName(match[2].toLowerCase()));
    return room.fetch(request);
  },
} satisfies ExportedHandler<Env>;

type Attachment = { role: "mac" } | { role: "phone"; conn: number };

export class Room extends DurableObject<Env> {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    // Keep-alive pings are answered without waking the room.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(request: Request): Promise<Response> {
    const role = new URL(request.url).pathname.split("/")[2];
    const token = (request.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (token.length < 32 || token.length > 128) return new Response("Missing credentials\n", { status: 401 });
    const tokenHash = await sha256Hex(token);
    return role === "mac" ? this.connectMac(request, tokenHash) : this.connectPhone(tokenHash);
  }

  private async connectMac(request: Request, tokenHash: string): Promise<Response> {
    const claimed = await this.ctx.storage.get<string>("macTokenHash");
    if (claimed && claimed !== tokenHash) return new Response("This Mac id belongs to another Mac\n", { status: 403 });
    const phoneKeyHash = request.headers.get("X-Phone-Key-Hash") ?? "";
    if (!/^[0-9a-f]{64}$/.test(phoneKeyHash)) return new Response("Missing phone key\n", { status: 400 });
    await this.ctx.storage.put({ macTokenHash: tokenHash, phoneKeyHash });

    // A new connection from the Mac replaces the old one; phones reconnect.
    for (const old of this.ctx.getWebSockets("mac")) safeClose(old, 4000, "Replaced by a newer connection");
    for (const phone of this.ctx.getWebSockets("phone")) safeClose(phone, 4001, "The Mac reconnected");

    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, ["mac"]);
    server.serializeAttachment({ role: "mac" } satisfies Attachment);
    return new Response(null, { status: 101, webSocket: client });
  }

  private async connectPhone(tokenHash: string): Promise<Response> {
    const expected = await this.ctx.storage.get<string>("phoneKeyHash");
    if (!expected || expected !== tokenHash) return new Response("Not linked with this Mac\n", { status: 403 });
    const mac = this.ctx.getWebSockets("mac")[0];
    if (!mac) return new Response("The Mac is not connected to the relay\n", { status: 503 });

    let conn = 0;
    do {
      conn = crypto.getRandomValues(new Uint32Array(1))[0];
    } while (conn === 0 || this.ctx.getWebSockets(`c${conn}`).length > 0);

    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, ["phone", `c${conn}`]);
    server.serializeAttachment({ role: "phone", conn } satisfies Attachment);
    mac.send(frame(OPEN, conn));
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message === "string") return; // only "ping", answered automatically
    const attachment = ws.deserializeAttachment() as Attachment;

    if (attachment.role === "phone") {
      const mac = this.ctx.getWebSockets("mac")[0];
      if (!mac) return safeClose(ws, 4404, "The Mac is not connected to the relay");
      mac.send(frame(DATA, attachment.conn, new Uint8Array(message)));
      return;
    }

    const bytes = new Uint8Array(message);
    if (bytes.length < 5) return;
    const type = bytes[0];
    const conn = new DataView(message).getUint32(1);
    const phone = this.ctx.getWebSockets(`c${conn}`)[0];
    if (!phone) {
      if (type === DATA) ws.send(frame(CLOSE, conn));
      return;
    }
    if (type === DATA) phone.send(bytes.subarray(5));
    else if (type === CLOSE) safeClose(phone, 1000, "Closed by the Mac");
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const attachment = ws.deserializeAttachment() as Attachment | null;
    if (attachment?.role === "phone") {
      this.ctx.getWebSockets("mac")[0]?.send(frame(CLOSE, attachment.conn));
    } else if (attachment?.role === "mac") {
      for (const phone of this.ctx.getWebSockets("phone")) safeClose(phone, 4404, "The Mac disconnected");
    }
    safeClose(ws, 1000, "Closed");
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    await this.webSocketClose(ws, 1011, "Error");
  }
}

function frame(type: number, conn: number, payload?: Uint8Array): ArrayBuffer {
  const out = new Uint8Array(5 + (payload?.length ?? 0));
  out[0] = type;
  new DataView(out.buffer).setUint32(1, conn);
  if (payload) out.set(payload, 5);
  return out.buffer;
}

function safeClose(ws: WebSocket, code: number, reason: string): void {
  try {
    ws.close(code, reason);
  } catch {
    // Already closed.
  }
}

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
