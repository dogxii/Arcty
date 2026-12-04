// Arcty Remote relay: lets a phone reach its Mac when they aren't on the same network.
//
// It only splices WebSockets. Mac and phone run their own end-to-end encrypted, mutually
// authenticated channel (Noise IK) through it, so the relay sees sizes and timing, never content,
// and can't pose as either side. One Durable Object per room (per Mac); hibernation keeps an idle
// Mac's connection free.
//
//   /v1/mac     Mac's control socket. x-arcty-room + x-arcty-secret (room = sha256("arcty-room:" + secret)).
//               It sends {"allow": [token hashes]}, receives {"incoming": sid}, and "ping" → "pong".
//   /v1/phone   x-arcty-room + x-arcty-token (sha256("arcty-token:" + token) must be allowed).
//               Gets "ready" once the Mac picked up, then carries the encrypted channel.
//   /v1/accept  Mac's side of one phone session: room + secret + x-arcty-session.
//
// Optional: set ALLOWED_ROOMS (comma-separated room hashes, e.g. as a secret) to serve only your
// own Macs; every other room is refused before it reaches a Durable Object.

import { DurableObject } from "cloudflare:workers";

const HEX64 = /^[0-9a-f]{64}$/;
const SID = /^[0-9a-f-]{36}$/;
const MAX_ALLOWED = 64;
const MAX_PHONE_SOCKETS = 16;

async function sha256hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

const reply = (status, text) => new Response(text + "\n", { status });

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/") return reply(200, "Arcty relay");
    const route = url.pathname.match(/^\/v1\/(mac|phone|accept)$/)?.[1];
    if (!route) return reply(404, "Not found");
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return reply(426, "Expected a WebSocket");
    // Arcty and Arcty Remote never send one; browsers always do.
    if (request.headers.has("Origin")) return reply(403, "Forbidden");
    const room = request.headers.get("x-arcty-room") ?? "";
    if (!HEX64.test(room)) return reply(400, "Bad room");
    if (env.ALLOWED_ROOMS && !env.ALLOWED_ROOMS.split(",").map((r) => r.trim()).includes(room)) {
      return reply(403, "Forbidden");
    }
    if (route !== "phone") {
      const secret = request.headers.get("x-arcty-secret") ?? "";
      if (!HEX64.test(secret) || (await sha256hex("arcty-room:" + secret)) !== room) return reply(403, "Forbidden");
    }
    const stub = env.ROOMS.get(env.ROOMS.idFromName(room));
    return stub.fetch(new Request("https://room/" + route, request));
  },
};

export class Room extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    // Keepalives are answered without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(request) {
    const route = new URL(request.url).pathname.slice(1);

    if (route === "mac") {
      for (const old of this.ctx.getWebSockets("mac")) close(old, 4000, "Replaced");
      return this.accept(["mac"]);
    }

    if (route === "phone") {
      const token = request.headers.get("x-arcty-token") ?? "";
      const allowed = (await this.ctx.storage.get("allow")) ?? [];
      if (!HEX64.test(token) || !allowed.includes(await sha256hex("arcty-token:" + token))) return reply(403, "Forbidden");
      const mac = this.ctx.getWebSockets("mac")[0];
      if (!mac) return reply(503, "Mac offline");
      if (this.ctx.getWebSockets("phone").length >= MAX_PHONE_SOCKETS) return reply(429, "Too many connections");
      const sid = crypto.randomUUID();
      const response = this.accept(["phone", "p:" + sid]);
      mac.send(JSON.stringify({ incoming: sid }));
      return response;
    }

    if (route === "accept") {
      const sid = request.headers.get("x-arcty-session") ?? "";
      const phone = SID.test(sid) ? this.ctx.getWebSockets("p:" + sid)[0] : undefined;
      if (!phone || this.ctx.getWebSockets("m:" + sid).length) return reply(404, "No such session");
      const response = this.accept(["m:" + sid]);
      phone.send("ready");
      return response;
    }

    return reply(404, "Not found");
  }

  accept(tags) {
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, tags);
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws, message) {
    const tags = this.ctx.getTags(ws);
    if (tags.includes("mac")) {
      if (typeof message !== "string") return;
      let control;
      try { control = JSON.parse(message); } catch { return; }
      if (Array.isArray(control.allow)) {
        const allow = control.allow.filter((h) => typeof h === "string" && HEX64.test(h)).slice(0, MAX_ALLOWED);
        await this.ctx.storage.put("allow", allow);
      }
      return;
    }
    const peer = this.peer(tags);
    if (peer) {
      try { peer.send(message); } catch { close(ws, 1011, "Peer gone"); }
    } else if (tags.some((t) => t.startsWith("m:"))) {
      close(ws, 1000, "Peer gone");
    }
    // A phone that talks before "ready" is ignored; it waits for the Mac.
  }

  async webSocketClose(ws, code, reason) {
    this.hangUp(ws);
  }

  async webSocketError(ws) {
    this.hangUp(ws);
  }

  hangUp(ws) {
    close(ws, 1000, "Closed");
    const peer = this.peer(this.ctx.getTags(ws));
    if (peer) close(peer, 1000, "Peer left");
  }

  peer(tags) {
    const own = tags.find((t) => t.startsWith("p:") || t.startsWith("m:"));
    if (!own) return undefined;
    return this.ctx.getWebSockets((own[0] === "p" ? "m:" : "p:") + own.slice(2))[0];
  }
}

function close(ws, code, reason) {
  try { ws.close(code, reason); } catch {}
}
