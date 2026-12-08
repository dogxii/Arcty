# Arcty relay

Lets Arcty Remote reach its Mac when the two aren't on the same network. The relay only splices
WebSockets: the iPhone and the Mac talk through it over their own end-to-end encrypted channel,
so it never sees content and can't pose as either side. Design: `docs/remote/PLAN.md`.

Each person runs their own relay. Cloudflare's free plan is enough for personal use, and it
never bills: past the daily limits, requests just fail until the next day.

## Deploy

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/dogxii/Arcty/tree/main/relay)

The button also appears in **Arcty › Settings › iPhone › Connect from anywhere**. Cloudflare makes
a copy of this folder in your GitHub account and deploys it. When it's done, copy the
`https://arcty-relay.<you>.workers.dev` address into **Relay address** in the same place. Phones
pick it up the next time they connect on the same Wi-Fi.

From the command line instead:

```sh
npm install
npx wrangler login
npx wrangler deploy
```

## Custom domain (optional)

`*.workers.dev` is blocked on some networks. If you have a domain on Cloudflare, open your deployed
`arcty-relay` Worker in the Cloudflare dashboard → **Settings › Domains & Routes › Add › Custom
Domain** (for example `arcty-relay.example.com`). Both domains reach the same Worker and room, so
your Mac secret and paired iPhone tokens stay the same: update **Relay address** in Mac
**Arcty › Settings › iPhone**, and (if you're already away from home) update the relay URL in
iOS **Settings › Macs › ⓘ** without re-pairing.

## Keep it to your own Macs (optional)

Anyone who knows the address can open rooms on your relay. To serve only your Macs, set
`ALLOWED_ROOMS` to their room hashes (comma-separated). A Mac's room is
`sha256("arcty-room:" + secret)`, with the secret from
`~/Library/Application Support/Arcty/Remote/relay.json`:

```sh
SECRET=$(plutil -extract secret raw -o - ~/Library/Application\ Support/Arcty/Remote/relay.json)
printf 'arcty-room:%s' "$SECRET" | shasum -a 256 | cut -d' ' -f1 | npx wrangler secret put ALLOWED_ROOMS
```

## Develop

`npx wrangler dev --port 8787`, then use `http://127.0.0.1:8787` as the relay address.
