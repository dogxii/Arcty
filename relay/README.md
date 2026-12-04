# Arcty relay

Lets Arcty Remote reach its Mac when the two aren't on the same network. It only splices
WebSockets: the iPhone and the Mac talk through it over their own end-to-end encrypted channel,
so it never sees content and can't pose as either side. Design: `docs/remote/PLAN.md`.

Run your own (Cloudflare's free plan is enough for personal use):

```sh
npm install
npx wrangler login
npx wrangler deploy
```

Then put the printed `https://…workers.dev` URL in Arcty › Settings › iPhone › Relay server.
Phones learn it the next time they connect.

Locally: `npx wrangler dev --port 8787` and `http://127.0.0.1:8787` as the relay server.
