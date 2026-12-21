# Privacy and security

> [!WARNING]
> **Third-party clients break Discord's Terms of Service, and your account can be banned.** Nothing on this page changes that. The sections below describe how the app treats your data, not whether Discord will accept it.

## Your token

- It's never in the code, logs or error messages.
- It's wiped from memory when the app exits.
- It's stored in the system's safe storage when possible: the keyring on Linux (through `secret-tool`) and Credential Manager on Windows. Without it, it goes in a file only you can read: `chmod 600` on Linux, inside your user profile (`%APPDATA%\larpercord\tokens`) on Windows. On Linux, a token file other users can read is ignored.
- With "Remember" on, it's only saved after Discord accepts it.
- When Discord sends a new token for the account (the `auth_token` in READY), the connection switches to it, the old one is wiped from memory and the new one is saved where the old one was.
- `LARPER_TOKEN` is read once when the app starts and removed from the environment right away (its bytes overwritten too), so the programs the app opens (plugin commands, the keyring helper, the browser, notifications, the sign-in window) don't inherit it. Only the app itself, restarted after an update, gets it back.
- `LARPER_VOICE_DEBUG`, `LARPER_DEBUG_MEDIA` and the debug log (Settings → Advanced) never contain tokens or keys, and the debug log also masks anything shaped like a token.

It's only sent to Discord.

## Read confirmations

Like the official client, the app tells Discord what you've read, at most once per channel every 3 seconds. It sends nothing on its own while the window is unfocused. Marking something as read or unread yourself always goes through, and your status doesn't change any of this.

## What stays on your computer

| What | Where | Control |
|---|---|---|
| Message cache | `messages/` in the cache folder: `~/.cache/larpercord/` on Linux (folders 700, files 600), `%LOCALAPPDATA%\larpercord\` on Windows | 200 messages per channel, 50 MB cap. Turn it off and erase it in Settings → Privacy |
| Search index | `busca.lci` next to each account's message cache | The messages search finds on this computer, up to 100,000. Follows the message cache switch and goes away with Clear cache; Settings → Privacy shows its size |
| Text read from images | Inside `busca.lci`, with the message the image came from | Only with Settings → Privacy → "Find text inside images" on (off by default) and Tesseract installed. Read on your computer, never sent anywhere, and cleared with Clear cache |
| Soundboard sounds | `mesa/` in the settings folder, listed in `settings.kdl` | Copies of the files you added; removing a sound deletes its copy |
| Drafts | `drafts.kdl` in the settings folder: `~/.config/larpercord/` on Linux (`chmod 600`), `%APPDATA%\larpercord\` on Windows | Sending a message clears its draft |
| Saved messages and notes | `saved-<account>.json` | Up to 500. Nothing goes to Discord |
| Name history | `historico/<account>/perfis.lph` in the settings folder (files 600) | Names, usernames, nicknames and picture IDs the app already received, the first time it saw each person and then only changes. Clear cache doesn't touch it; Settings → Privacy turns it off and deletes it |
| Call history | `historico/<account>/calls-YYYY-MM.lch` in the settings folder (files 600) | Who joined and left voice channels while the app was open. 90 days and 8 MB at most; Settings → Privacy turns it off and deletes it |
| Last seen | `historico/<account>/visto.lpv` in the settings folder (files 600) | When the app last saw each friend and DM partner online, one small record per person. Ex-friends and anything older than 90 days are dropped; Settings → Privacy turns it off and deletes it |
| Alert words, filters, ignored people | `settings.kdl` | Nobody is told |
| Message log | Local, on screen | Off by default |
| Each person's call volume, Mute for Me, Remove noise and Even out volume | `settings.kdl`, by user ID | Nothing goes to Discord |
| The mascot's reactions to what you write | Worked out on your computer as you type; only the little plant's days are saved, in `settings.kdl` | Nothing goes over the network |

On Windows, these folders are inside your user profile, which other users can't open. The complete list is in [Settings and files](page:settings).

## What goes over the network

The only request that isn't to Discord or its CDNs is the update check: when the app opens (if "Check when opening" is on) or when you press the button, it asks `github.com` which release is the latest (the address of the project's latest release, not GitHub's API), and sends no account data. Downloads come from GitHub and are checked against a signed list. The What's new card that shows after an update (and from Settings → What's new) also downloads the short clips of its pages from the project site, `rshacudevidro.github.io`, only while it's open and with no account data; they stay in the cache folder, and **Clear cache** removes them.

The soundboard's **Find sounds** tab talks to `www.myinstants.com` or `soundbuttonsworld.com`, only while you have it open, through the proxy in your settings, with no cookies and no account data.

On Windows there's one more, only when you click it: Settings → Chat → **Download FFmpeg** downloads about 80 MB from `github.com/BtbN/FFmpeg-Builds`, a third-party project, and checks it against a SHA-256 written into the app. On Linux, FFmpeg comes from your system's packages and the app downloads nothing.

- **Discord**: gateway, REST and media. The name and call history only keep what already arrives; **Messages in All Servers** is the one feature that asks Discord's search for more, one server at a time and only while you have it open.
- **External media, only when you ask for it**: animated Tenor and Giphy GIFs are off by default because those sites see your IP. When off, you get a still preview through Discord's proxy.
- Links open in your browser. A link whose text shows a different address (a masked link) and links in bot and website cards ask first, showing the real domain, unless the domain is Discord's or one you chose to trust; the trusted list is in Settings → Privacy → Links.
- **Discord's login page and hCaptcha, only when you ask for it**: **Sign in with email and password**, and the captcha Discord sometimes asks for, open a small window of their own that talks to `discord.com` and `hcaptcha.com` only (see [Your account](page:account)). The captcha page never has your token, and the email sign-in window hands the app nothing but the token.

Media downloads only go to allowed hosts, redirects are checked, images are limited to 8192 pixels per side, and downloads stop at 32 MB for images and 64 MB for video.

There's no telemetry or analytics in the app.

## Proxy

Settings → Network has a type (HTTP, HTTPS, SOCKS5 or SOCKS5h), address, port, login and password. The login and password can hold any character, and pasting a full URL like `socks5://user:pass@host:1080` into the address fills every field. For Tor, use SOCKS5h at `127.0.0.1` port `9050`.

By default, the proxy applies to media from outside Discord. **Use the proxy for everything** also routes the API, images, videos and the gateway through it (the gateway from the next connection on).

The sign-in screen has the same form under **Connect through a proxy**. Saving it there also turns on **Use the proxy for everything**, so signing in goes through the proxy too. If signing in can't reach Discord (the address isn't found, the connection is refused, times out or fails TLS, or the proxy doesn't answer), the sign-in card says "Can't reach Discord — try a proxy?" with the reason and a button that opens the form.

Voice calls never go through the proxy, not even with **Use the proxy for everything** on. They connect straight to Discord's voice servers, which see your IP. If your IP must stay hidden, don't join calls.

## Plugins

Plugins run with your account, so only use files you've read and understand. The sandbox limits what they can do:

- A plugin never sees your token or your email.
- No file, process or socket access. `io`, `os.execute`, `os.remove`, `os.getenv`, `require`, `package`, `debug`, `coroutine`, `load`, `loadfile`, `dofile`, `collectgarbage` and `string.dump` don't exist.
- About 5 million instructions per call and 8 MB of memory per plugin, on a thread of their own.
- `larper.send` only works directly from a gesture on that plugin (its command, keybind, button or menu entry), because automatic replies would turn your account into a self-bot.
- The only network is `larper.http`: HTTPS only, to hosts the plugin declares and you approve one by one in Settings → Plugins, with no cookies, token or Discord headers. Nothing goes out until you approve. A plugin with the `links` capability can also open an address in your browser, when you click something of its own, and its card says so.
- A plugin's data stays in `plugin-data/` in the settings folder (`~/.config/larpercord/` on Linux, `%APPDATA%\larpercord\` on Windows), separate per plugin and account, readable only by you. The plugins that come with the app don't keep the text of messages after they're deleted.

The details are in [Lua plugins](page:plugins).

## Streamer mode

Hides your email and username in settings. It doesn't hide anything else on screen.

## Reporting a problem

Open an issue on [GitHub](https://github.com/RshaCuDeVidro/larperCord/issues). If it involves leaking a token or anything sensitive, don't include real tokens in the report.

## If Discord locks your account

Discord disables accounts or forces a password reset when it thinks an account is a spam bot or was compromised. It can happen on any client, but third-party clients tend to trigger it more often. It already happened to this project's developer, after a day of testing. **Use a secondary account.**

These are the usual triggers people report, so do them in the official client:

- joining or leaving servers, the most common one
- disconnecting and reconnecting often, which includes restarting the app over and over
- opening DMs with new people
- changing your friends list
- editing your profile while connected here

If it happens, reset your password from discord.com. If the account stays locked, [appeal here](https://support.discord.com/hc/en-us/requests/new?ticket_form_id=360000029731). Discord doesn't publish these rules, so this list comes from the experience of people who make third-party clients.

## If your antivirus complains

The Windows build isn't signed, so SmartScreen warns about it. A scanner may also call it a Discord token stealer, likely because a Discord client is full of the same words a stealer has, such as "token" and "Authorization". One sandbox scored version 0.5.0 that way from a pattern rule, while its behavior report showed no credential access and, in demo mode, no network at all.

The token only goes to Discord, and it stays in the system keyring (Credential Manager on Windows) or, without one, in a private file. The code is public, so you can read it or build it yourself. Only download larperCord from this repository.
