<div align="center">

# larperCord

**A native Discord client for Linux and Windows, at about 130 MB of RAM, whose entire interface is a theme file.**

Zig · SDL3 · Dear ImGui · FreeType · zero Electron

**English** · [Português](README.pt-BR.md)

![larperCord themes](docs/themes.png)

*The same binary and the same data, only the `.kdl` file changes. There are 11 themes, each in light and dark. The last tile is `cupertino` in light.*

</div>

> [!WARNING]
> **Third-party clients break Discord's Terms of Service**, and your account can be banned.
> Use it at your own risk, ideally with a secondary account. This project has no affiliation
> with Discord Inc. With no token configured, the app runs in a **demo mode** with fake data.

### If Discord locks your account

Discord disables accounts or forces a password reset when it thinks an account is a spam bot or was compromised. It can happen on any client, but third-party clients tend to trigger it more often. It already happened to this project's developer more than once: after a day of testing, and right after being kicked from a server. **Use a secondary account.**

These are the usual triggers people report, so do them in the official client:

- joining or leaving servers, the most common one, and being kicked or banned from one
- disconnecting and reconnecting often, which includes restarting the app over and over
- opening DMs with new people
- changing your friends list
- editing your profile while connected here

Since 0.6.7 the connection itself looks like the Chrome the app says it is: the same TLS handshake (JA4) as Chrome and HTTP/2 with Chrome's settings, in the Linux and Windows releases (`tools/tls_check.sh` compares the two, without a token; a Windows build made with the DLLs, without `-Dsingle-exe=true`, keeps the official curl's own TLS). Since 0.7.1 the requests also carry what the web client keeps from one visit to the next: the current Discord build (read from discord.com/app once a day at most, never holding up startup), the cookies discord.com sets (kept per account, sent only to discord.com and deleted with the account) and the web client's launch and usage-session IDs, and the QR code login takes the login page's fingerprint first. With the debug log on (Settings → Advanced), each API request and gateway op that goes out is written down without the token or any content, so if your account gets flagged you can see what the app sent right before.

If it happens, reset your password from discord.com. If the account stays locked, [appeal here](https://support.discord.com/hc/en-us/requests/new?ticket_form_id=360000029731). Discord doesn't publish these rules, so this list comes from the experience of people who make third-party clients.

### If your antivirus complains

The Windows build isn't signed, so SmartScreen warns about it. A scanner may also call it a Discord token stealer, likely because a Discord client is full of the same words a stealer has, such as "token" and "Authorization". One sandbox scored version 0.5.0 that way from a pattern rule, while its behavior report showed no credential access and, in demo mode, no network at all.

The token only goes to Discord, and it stays in the system keyring (Credential Manager on Windows) or, without one, in a private file. The code is public, so you can read it or build it yourself. Only download larperCord from this repository.

## Why

The official client is a whole browser dressed up as an app. On the same PC:

| | RAM (PSS) | Idle CPU | Binary |
|---|---|---|---|
| Vesktop (Electron) | **1279 MB** | 12–47%¹ | 287 MB |
| Discord Phoenix (Rust) | ~290 MB² | 0.1%² | not released |
| **larperCord**, real account | **~130 MB**³ | **0–0.4%**⁴ | **~14 MB** |

<sub>¹ Average since launch, measured with `ps`. Arch Linux, Hyprland, GTX 1050 Ti, 1280×800 window, `ReleaseFast` build.
² Not measured by us and not a side-by-side test: an early Windows 11 build, from a Task Manager screenshot [posted by Discord's CTO](https://x.com/svishnevskiy/status/2118081920194203799). The app isn't out yet.
³ 125–140 MB in one account's normal use on the same PC, about 70 MB right after opening. Yours depends on your servers, members and images; Settings → Performance shows where it goes. About 35 MB of the total is the NVIDIA driver, libraries and fonts. The published Linux file carries SDL3, libcurl and OpenSSL inside: side by side in demo, it used about 2 MB more than a build using the system's copies.
⁴ Measured with `tools/membench.sh`, with demo data, a real window and GIF autoplay off. An animated GIF on screen costs about 2.5% CPU.</sub>

## What's in it

- **Themes that rearrange everything.** A layout tree (`row`/`column`/`flex`/`gap`), 11 components
  with variants, colors overridden per layout piece (`c-text="#fff"`), styles, and color tokens with expressions (`mix(wal:0, black, 0.4)`).
  [Theme guide →](themes/README.md)
- **Reloads on save.** Edit the `.kdl` and the window changes right away (inotify on Linux, folder
  change notifications on Windows; no polling). Errors show up as `file:line:column`.
- **Follows your wallpaper.** On Linux, themes with `palette "wal"` use pywal's colors and follow the change.
  On Windows the colors are only read when the `HOME` variable is set, and they don't follow the change live
  ([details](themes/README.md#top-level-nodes)); otherwise these themes use the default palette.
- **Real blur on Linux.** The `vidro` theme has a transparent background and your compositor (Hyprland, KDE…)
  applies the blur, at no cost to the app. Windows has no blur: there, turn on the theme's "Opaque background"
  option for solid cards.
- **Connects to the real Discord**: WebSocket gateway with heartbeat, **session RESUME**,
  **zlib-stream** and reconnects; IDENTIFY and headers in the web client's format (the same
  approach as the web client). REST for history, sending, editing, deleting, reactions and "typing",
  one request at a time and respecting the rate limit.
- **Real voice calls**: voice gateway v8, UDP/RTP, Opus at 48 kHz stereo, **DAVE (E2EE)** through
  libdave/MLS, mic and output through SDL3, mute/deafen, a "speaking" ring and a **mixer with a
  volume per person**. The voice thread only starts when you join a call.
- **Cameras and streams**: whoever turns on their camera shows up on video in their call tile
  (click for focus or fullscreen), and **Watch Stream** opens someone's Go Live stream over a second voice
  connection with its own DAVE session. H.264, VP8 and AV1 through the system's FFmpeg, loaded at runtime,
  with hardware decoding above 720p when it's offered (with NVIDIA's VA-API driver, only for a video shown
  large); only what's on screen is decoded, and FFmpeg only loads once someone's video shows up and unloads
  again after 15 seconds without video. The camera button on the call bar sends **your own camera**
  (V4L2 on Linux, Media Foundation on Windows), encoded as H.264 on the graphics card or the CPU, or as
  VP8, with DAVE on each frame; your tile shows it mirrored. **Share Your Screen** goes live with a screen
  or window (the system's picker through the portal and PipeWire on Linux; DXGI duplication for screens and
  Windows Graphics Capture for windows on Windows), encoded on the graphics card (NVENC, VA-API, Media
  Foundation) or the CPU, at 720p, 1080p, 1440p or the screen's own size, at 15, 30 or 60 fps, on any
  account (Auto picks 1080p with a hardware encoder, 720p without), optionally with its sound.
- **Calls in DMs and groups**: the phone button in the header calls; an incoming call shows a card with
  Accept and Decline, a ringtone (silent in Do Not Disturb or a muted conversation), a system notification
  and a taskbar flash, even from the tray. Right-click the mic or headphone button to switch devices
  mid-call; `Ctrl+Shift+M` mutes and `Ctrl+Shift+D` deafens.
- **Discord interactions**: right-click menus on messages, users, channels and servers, with the less used
  items in submenus (React ▸, Save ▸, Copy ▸, More ▸; Settings → Features turns them off);
  a hover action bar; **replies** (with the little curve and a click that jumps to the
  original); **edit** (`↑` in the empty box edits your last one); **delete**; **reactions**;
  mouse **text selection** across several messages + `Ctrl+C`; a **profile card** with
  "Message @someone"; **direct messages**; mentions highlighted by Discord's rule (you, your roles,
  @everyone and @here, as the server allows).
- **Sending options**: choose whether a reply pings its author, send silently (`@silent`), without link
  previews or without pinging anyone, and mark each file as a spoiler or give it alt text. Create
  polls from the `+` in the message box (a question, 1 to 10 answers, how long it stays open, multiple
  answers or not; only where you may send polls) and end your own early, vote in polls and see who
  voted, see who reacted, and page through more than 50 pins.
- **Private pictures**: photos and videos go without their location and camera details (Settings → Privacy,
  on by default; the file on your computer isn't touched), and an image in the tray can be cropped or have
  parts hidden with big pixel blocks or a black bar before it's sent.
- **Writing and media**: a message over your account's limit goes as several (cut between paragraphs and
  sentences, code blocks kept whole when possible, in order and waiting out slowmode), with a character
  counter near the limit; a formatting bar on selected text (bold to spoiler, code, quote and link); an **@**
  on the hover bar that mentions the author; the image viewer pages through the conversation's images and
  searches one on the web; and **See contents** lists a .zip and downloads one file from it without the
  whole zip. Settings → **Features** lists every optional feature with its switch.
- **Messages that delete themselves**: **Delete After…** on your own message (5 minutes to 7 days), or in
  the send options for the next one. An hourglass shows the time left, and the app deletes it on time, even
  from the tray, or as soon as it connects again if it was closed. The list stays on your computer.
- **Send later**: **Send later…** in the send options (next to GIF) schedules what's in the box: in 30
  minutes, in 1 hour, tomorrow at 9:00, or a date and time you pick or type (`18:30`, `2h`, `tomorrow
  9:00`). Discord has no scheduled messages for users, so larperCord sends it on time while it's open
  and connected; if it was closed or offline then, it asks when you're back (send now, another time or
  cancel) instead of sending late on its own. A strip above the box shows the channel's scheduled
  messages, and the Scheduled tab next to saved messages lists them all to edit, send now or cancel. In
  slowmode it waits and goes out on its own; one Discord refuses (no permission, a deleted channel)
  stays there with the reason. Text only,
  kept per account on your computer; Settings → Features turns it off.
- **Color swatches**: `#ff5500`, `rgb(255, 85, 0)` and `hsl(…)` in a message, in code too, get a small
  square of that color; hover it for hex and rgb, click it to copy the code. Issue numbers and years
  (`#123`, `#2024`) aren't colors.
- **Message link previews**: a link to a Discord message gets a card with who wrote it, the start of the
  text, the attachments or a thumbnail and the channel; click it to jump there. A message the app doesn't
  have is asked from Discord only when its card shows up, in channels you can read, once per session.
- **A tidier message box** (optional): the microphone, send options, GIF and emoji go behind one button
  at the end of the box, shown with a click or while the mouse is over the box.
- **Caption a GIF**: **Aa** on a GIF in the picker opens a two-column studio with live preview and a 3-tab
  inspector (**Style**, **Text**, **Effects**): four layouts (**Meme** bar, **Cutout** curved arc, **Bubble**
  in Comic / Thought / Shout / Pill shapes, and **Top/Bottom** Impact), 6 presets, custom `#RRGGBB` colors,
  5 font families, line height / padding / opacity / stroke sliders, and GIF effects (0.5×–4× speed, Reverse,
  Boomerang, Flip H/V, Deep Fry / B&W / Invert / Sepia / Triggered filters, and Shake), sent as a real animated
  GIF (shrunk to fit 10 MB when needed).
- **What changed in an edit**: on a message the app saw before it was edited, "(edited)" shows the changes
  word by word (removed in red, added in green), with the last 3 versions kept in memory.
- **Talk time in calls**: how long each person talked, with bars, when you leave a call and from the call
  bar while you're in it. In memory only, never sent anywhere.
- **Explain Permissions…**: from a member's menu or a channel's Permissions tab, Discord's permission math
  step by step for that member and channel, ending with yes or no and the step that decided each one.
- **Channel tabs**, a command palette with fuzzy search (`Ctrl+K` / `Ctrl+Shift+P`: channels, DMs,
  servers, themes, status, mark as read and the toggles), keyboard shortcuts and optional
  vim-style navigation (`j`/`k`, `gg`/`G`, `J`/`K` switches channel, `/` searches).
- **Panels your size**: drag the edge of the channel list, the member list or the panes of a split view; a double-click goes back to the theme's width. Your choice is saved and follows you between themes, and the conversation always keeps enough room.
- **Lua plugins**: `.lua` files in your plugins folder (`~/.config/larpercord/plugins/` on Linux,
  `%APPDATA%\larpercord\plugins\` on Windows) that add panels, right-click
  entries, notes under messages, commands and reminders, on a thread of their own with an instruction
  and a memory limit, so they can't hold up the interface. Scam guard, CVE radar, GitHub cards, what did I miss, translate,
  reminders, highlights, clean links, and links and files come with the app. [Guide and API →](docs/plugins.md)
- **Voice settings.** In Settings → Voice you pick the microphone and output (remembered by name, back to the default if they disappear, switchable mid-call), adjust volumes, see the mic level live and use "Test microphone" to hear yourself. Voice activity has an adjustable threshold on the meter or an automatic mode that learns your background noise. "Push to talk" takes a key or mouse button and works while the window is focused (SDL has no portable global shortcut). There's a high-pass against rumble, a noise gate and a sound for each call event (joining, leaving, someone else joining or leaving, mute, deafen, the ringtone), built-in or your own WAV or Ogg Opus file, each of which can be turned off. A new message sound plays for DMs and mentions when you're not looking at the conversation (not for muted ones, nor in Do Not Disturb), with its switch in Settings → Notifications. The voice panel shows ping, quality by color and when you're transmitting, and warns you if the mic doesn't open or if the server muted or deafened you. Other people's mute and deafen show in the call list.
- **Runs on Linux and Windows.** Linux prefers native Wayland in a Wayland session, with X11 fallback. Windows 10/11 builds come from the same code; tokens stay in Credential Manager.
- **Stays in the tray.** The icon sits in the system tray from launch until you quit, with Open and Quit in its menu even while the window is open, and closing keeps the app connected there. A left click on the icon shows or hides the window. "Close to tray" in Settings → Advanced turns it all off: no icon, and closing quits. Without a tray, closing quits. Opening it a second time brings up the running window. On Linux the tray needs a StatusNotifier panel. Settings → Advanced → System can also open it when the computer starts, already minimized to the tray if you like (an autostart entry on Linux, the Run key on Windows; off by default), and make it the app for `discord://` links, so the browser's "Open in app" and links from other programs open in the running window.
- **Control from outside.** `larpercord ctl` talks to the running app: mute, deafen, push to talk, show or hide the window, open a channel and read the unread counts, from scripts, a waybar or polybar module or a compositor shortcut, which gives Linux a global push to talk (Hyprland, Sway, KDE, GNOME). Only your user can use it, and Settings → Advanced turns it off. [Guide →](docs/ctl.md)
- **Reply from the notification.** DM and mention notifications get Mark as read and Reply buttons, and clicking one opens that conversation at the message, even from the tray. Mark as read and an inline reply don't bring the window up, and a reply follows the same rules as the text box (slowmode, permissions, timeouts) and says so when it can't go out. On Linux they go straight over D-Bus: KDE Plasma has the text box in the notification, GNOME has the buttons and Reply opens the conversation ready to reply; without a notification server it falls back to notify-send. On Windows they're real toasts with a text box, falling back to the old balloon. Settings → Notifications → "Reply from the notification".
- **Updates itself.** Checks when opening or from Settings → Updates. One button downloads, installs and restarts. Updates are signed, and a version without the right signature isn't installed. There's a restart button and a What's new page with the changes in each version, and after an update a What's new card shows what changed with short clips (new installs get a tour of the app).
- **Video volume.** The in-app player has a volume slider, remembered between runs.
- **Soundboard.** Up to 120 WAV, MP3 or Ogg Opus sounds (up to 60 s) in a searchable grid on the voice bar
  with drag-and-drop reordering, favorites, custom categories, colors, emojis, per-sound trim, right-click
  editing, per-tile stop, real-time Pitch/Speed (50%–200%), loop per sound, file drop import, and **Find sounds**
  (with ✓ on already-saved sounds and play-directly-in-call): in a call they go into your microphone, after
  noise suppression, and playing one transmits even with voice activity idle or push-to-talk up (muted,
  nothing goes out). "Hear it too", "Stop all" and overlapping sounds; `larpercord ctl sound-play <name>`
  for global shortcuts. Files are copied to the settings folder and shared by every account.
- **Stages, Discord's soundboard, reactions and events.** Stage channels with Speakers and Audience,
  Request to Speak and the moderator controls; Discord's own soundboard (everyone in the call hears it,
  through the call output, never your mic), emoji reactions that float over people in the call, the voice
  channel status, and the server's scheduled events with "I'm Interested", create, edit and start.
- **Microphone noise suppression.** Settings → Voice → Noise suppression (Off / RNNoise), on by default and switchable mid-call. It uses [RNNoise](https://github.com/xiph/rnnoise) 0.2 (BSD), built into the executable and running on your computer, with no internet. It reduces steady noise such as fans, hiss and air conditioning; typing and bangs may get through, other voices stay and yours may get a bit muffled. It delays your mic by 20 ms and costs about 2% to 3.5% of a core on a 2011 Core i5 while the mic is open, and less on newer processors; off, muted or with the push-to-talk key released, it costs nothing.
- **Echo cancellation.** Settings → Voice → Echo cancellation, on by default like Discord and switchable mid-call: someone on speakers no longer sends the call back to everyone. The reference is what the call plays to your output, taken right after SDL mixes it, and [SpeexDSP](https://www.speex.org) 1.2.1's echo canceller (BSD, built into the executable) removes it from your mic before the noise suppression, with its residual echo suppressor after the linear filter. It learns your room in a couple of seconds of the others talking, covers up to 200 ms of echo, adds 10 ms to your mic and costs about 2% of a core on a 2011 Core i5 during a call; off or outside a call it costs nothing, and with headphones it simply finds no echo. Sounds that play on their own (notification sounds, the ringtone) aren't part of the reference.
- **Bots and apps.** Bots and webhooks carry a BOT tag (with a check mark when verified). Discord's newer component messages (Components V2) show text, thumbnails, separators, galleries, files and link buttons. Buttons, select menus and bot forms (modals) work, and `/` lists the slash commands of the server's bots and of your apps, with a panel for their options and files. A bot's reply shows who used the command ("Ana used /ticket open"), command mentions are pills that open that command, and "Apps…" in the menu of a message or a person runs the bots' message and user commands. Forwarded messages appear as cards.
- **Discord markdown.** Headings, `-#` small text, quotes, lists and `[text](url)` links, which show the real address on hover. Code blocks have line numbers, and text in embeds can be selected and copied.
- **Manage what's yours.** Edit a server (name, description, icon, banner) or a group DM (name, icon, members), and edit or delete threads when you have permission. Server Settings covers channels and their permissions, roles (with role icons), emoji, stickers and soundboard sounds, invites, the audit log, AutoMod rules, webhooks and integrations, safety setup (verification, content filter, 2FA, raid alerts, pausing invites and DMs), members (search, roles, timeout, kick, ban and pruning), Community (welcome screen, rules screening and onboarding), the widget, the custom invite link and the server template, each tab only when your role allows it; drag channels, categories and roles to reorder them, and Browse Channels picks what shows in servers with onboarding. Server banners appear at the top of the channel list and on invite cards; click one to see it in full.
- **Moderation.** Kick, ban, time out and server mute or deafen from a person's menu, only when your role allows it, with a reason for the audit log; a Bans list in the server menu. The message box shows slowmode and says why you can't send (permission, a locked thread, a timeout, an AutoMod quarantine). Joining from an invite warns first, and servers with rules or onboarding open them in the app.
- **People and servers at a glance.** Hovering a server shows a card with its owner, creation date, members and online count when known, the day you joined and its boost level. Small icons next to a name show where the person is connected from (desktop, mobile, web, console). Profiles look like Discord's, with Nitro theme colors and profile effects, and names carry their nameplates, Nitro styles and server tags. Pin DMs and group DMs to the top of the list (only on this computer), see someone's last message in a server from their profile with a click that jumps to it, and "Hide Muted Channels" per server like the official client. Online friends and your server count sit under the Direct Messages button, the member list starts with how many are online, and animated dots mark the channels and DMs where someone is typing. The counters, the platform icons, the typing dots and the last message each turn off in Settings, and themes can restyle or hide the icons, counters and dots.
- **Who's who, over time.** A profile shows the names someone used before (display names, usernames and nicknames in each server), "Messages in All Servers" in their menu lists everything they sent in your mutual servers and your DM, newest first, and friend nicknames give a friend a name only you see. "Call history" in a voice channel's menu lists who joined and left, when and for how long.
- **Find any setting.** Settings have a search bar at the top of the menu (`Ctrl+F` while they're open) that finds options on every page and jumps to them.
- **Your account, synced.** Block, ignore, friend requests (also by username), mute and notification levels, your status with a duration, a custom status and your profile's display name, pronouns, About me, avatar (with a crop), banner and banner color are saved to your Discord account, like the official app, and so are your profile theme colors, display name style and the avatar decoration, profile effect and nameplate you own from the Shop (with a live preview of your card), and each server's profile (nickname, pronouns, About me, avatar, banner and colors) from the server menu. When Discord refuses something, like a banner without Nitro, its reason shows next to the button. Message requests and spam stay apart from your DMs. Rich Presence shows the game you're playing, and games without it (like Dota 2) show up by their running program, from a list you pick or, like the desktop app, from Discord's own list of games, with the game's name and picture, and what's playing in Spotify on your computer shows as "Listening to Spotify"; all off by default. After 10 minutes without using the computer you show as Idle and notifications go to your phone, like the desktop app (also while the window is in the tray).
- **Text in any language.** Arabic letters are joined and right-to-left text comes in the right order ([GNU FriBidi](https://github.com/fribidi/fribidi)). A letter the theme's font lacks, in any script, comes from a system font that has it, looked up only when such text appears.
- **Interface in your language.** Portuguese, English, Japanese and Russian come with the app, and any other language is one `.kdl` file with the English text and its translation: drop it in the translations folder and it shows up in Settings → Language, updating as you save. Plural forms follow each language's rules. [Translate in the browser →](https://rshacudevidro.github.io/larperCord/translate.html)
- **Code diagnostics (optional).** See errors while typing a code block, from a language server you choose. Off by default, nothing bundled or downloaded. [Guide →](docs/lsp.md)
- **Inspector (F12).** Developer tools for the app itself: pick anything on screen to see which theme line draws it, its colors by theme name and its contrast; see every request to Discord and every gateway frame (never your token), the log, internal events and the cost of each frame; and drive it from a command line. [Guide →](docs/inspector.md)
- **Threads and forums.** Active threads nested under the parent channel (collapsible, with unreads), opening as a normal conversation, with tabs, split view, drafts, cache and search; a card with the message count and last activity on the message that started it; create, join, leave, rename, tag, archive and lock threads from the menu, and see archived ones, private ones included. Forums and media channels show the list of posts instead of a conversation, with local search, sorting by activity, pages on demand and "New Post" with title, tags and text. Permissions come from the parent channel, and the member list shows who's in the thread.
- **Voice channel chat.** Voice and stage channels have their own text chat, and it opens without joining the call: the speech bubble that appears on the channel row under the mouse, or "Open Chat" in its menu. It works like any conversation, with history, sending, unreads and mentions (also in the inbox and in "Mark All as Read"), tabs, drafts and search, and follows Discord's rules: without Connect in the channel, its chat doesn't open either.
- **Announcement channels.** "Publish" in a message's menu sends it to every server following the channel (your own messages with Send Messages, other people's with Manage Messages too, once per message), and "Follow Channel…" in the channel's menu picks one of your text channels, searchable by name, to receive its posts. Only channels where you can manage webhooks are listed, and the item only shows when there's one.
- **Emoji and autocomplete.** Custom emoji show as images (animated too), large when the message is only emoji, and in reactions. PNG, APNG and GIF stickers show as images, and the Stickers tab in the GIF picker sends them. The picker has the full Unicode list, search in Portuguese and English, recents and your servers' emoji, and warns when an emoji needs Nitro. In the text box, `@`, `#`, `:ab` and `/` (slash commands) open a list (arrows, Tab/Enter, Esc or click); names with spaces become real mentions when sent. In a big server, `@` also asks Discord for members whose name starts with what you typed, so people who are offline can be mentioned too (after a short pause, within Discord's limit of one member request per server every 30 s). In data saver mode, custom emoji become `:name:`, with nothing downloaded. To regenerate the table: `tools/gen_emoji.py`.
- **Read state synced with Discord**: unreads and mentions correct on open, `MESSAGE_ACK` from another device clears them here, confirmations like the official client's (at most one per channel every 3 s; none on its own with the window unfocused), "mark as read" per channel, per server and for everything at once (right-click the Direct Messages button, the inbox or the command palette: every server and DM in one request), "mark as unread" from a message.
- **NEW MESSAGES line** with a button that jumps to the first one and "mark as read"; the channel opens at the first unread (you can turn it off in Settings → Chat).
- **Pinned messages**: a pin in the header, pin and unpin from the menu; jumping to any old message loads around it, with "Jump to present".
- **Discord links open in the app** (`ptb.` and `canary.` too); invites become a card with the server and its members, a Join button (Go to server when you're already in it) and Open in browser.
- Clicking `@someone` opens the profile, `#channel` opens the channel; the timestamp shows the full date on hover.
- **Inbox** (`Ctrl+I`): unread DMs and mentions from every server, by channel, with
  previews, jump to the message and "mark all as read"; a tab with Discord's recent mentions.
- **Saved messages with notes** (`Ctrl+Shift+S`, right-click → Save → Save Message): kept on your
  computer in `~/.config/larpercord/saved-<account>.json` (`%APPDATA%\larpercord\saved-<account>.json`
  on Windows), so they work offline, and synced with your Discord account like "Save for later" in
  the official app: one saved on your phone shows up here, and the other way around. Notes stay on
  your computer. Settings → Features → "Saved messages on your Discord account" turns the sync off.
- **Message reminders** (right-click → Save → Remind Me…): in 20 minutes, 1 hour, 3 hours, tomorrow at
  9:00, next week or a date and time you pick, with an optional note. When it's due a notice stays
  on screen (jump, snooze 10 minutes, done), the corner mascot brings it, and with the window
  unfocused or in the tray a desktop notification goes out (not on Do Not Disturb). One that came
  due with the app closed shows up when it opens. A pending reminder also goes to your Discord
  account (the saved message with a due time), so one set in the official app shows up and goes off
  here too (same switch). Kept in `lembretes-<account>.json` next to the saved messages.
- **Local cache and offline search.** The last 200 messages seen in each channel stay in
  `~/.cache/larpercord/messages` (`%LOCALAPPDATA%\larpercord\messages` on Windows; 50 MB cap, and on
  Linux folders 700 and files 600): the conversation appears
  right away on open and the real history arrives on top, without jumping the scroll. `Ctrl+F` answers
  on every keystroke from a local index of the messages already on your computer, without internet
  ("hypr" already finds "hyprland"), with `from:name`, `in:channel`, `mentions:name`, `has:link`,
  `has:image`, `has:file`, `has:video`, `has:sound`, `before:` and `after:`. In a server it searches
  that server, and inside a channel `Ctrl+F` searches just that channel (remove the "in:" chip to widen it
  to the server, and again to search everywhere); Enter, or a one-second pause while typing,
  adds what Discord finds (on the DM side, in that conversation or in all your DMs and group DMs at
  once). Two people with the same name are told apart (the list asks which one). Clicking a
  result jumps to the message. You can turn it off and erase it in Settings → Privacy.
- **Text inside images.** With [Tesseract](https://github.com/tesseract-ocr/tesseract) installed (it's
  loaded at runtime, nothing is bundled or downloaded), Settings → Privacy → "Find text inside images"
  reads the images the chat already downloaded, one at a time while the app is idle and outside calls,
  and local search finds their text: "error 500" finds the screenshot, and the result says which image.
  "Copy Text from Image" in the image viewer copies what's written in it, "Read a Region" (or `T`) reads
  only the rectangle you drag over it, and "Read this conversation's images" reads the loaded ones on purpose. Off by default; the text stays in the account's cache.
- **Multiple accounts.** Your own name's menu lists the saved accounts (name and picture) and switches
  right away; "Add account" goes back to sign-in without forgetting the others. The sign-in screen
  lists them too, and a token Discord refuses is forgotten instead of being tried again.
- **Discord-style settings** (`Ctrl+,`): 19 pages, theme switching with thumbnails,
  accent color and corners, **custom colors per theme and mode in hex**, font scale,
  compact mode, reduced motion, 12/24 h clock, spoilers…, saved in
  `~/.config/larpercord/settings.kdl` (`%APPDATA%\larpercord\settings.kdl` on Windows). If
  `XDG_CONFIG_HOME` or `XDG_CACHE_HOME` is set, the app uses it instead, on both systems.
- **Discord markdown**: **bold**, *italic*, ~~strikethrough~~, `code`, ||spoiler||, `<@id>`/`<#id>`
  mentions, links and color emoji; code blocks highlighted by their label (zig, c/cpp,
  js/ts, py, rust, go, sh, json, lua…) with a "Copy" button; a preview above the box while you type.
- **Videos playing in the conversation** (attachments and direct .mp4/.webm links) with **FFmpeg 7, 8
  or 9, if present** (loaded only on the first play, no build dependency): play/pause,
  progress bar, sound and fullscreen (the button, a double-click or F: the window goes fullscreen,
  the controls hide while it plays, Space, arrows and M work, Esc puts the window back as it was);
  up to 480p in the conversation, up to the screen size (at most 1080p) in fullscreen, and about
  30 fps. Without FFmpeg, the video opens in the browser. On Linux it's your distro's `ffmpeg`
  package. Windows has none, so Settings → Chat → Videos gets it once
  (Check for FFmpeg, then Download FFmpeg): about 80 MB from github.com/BtbN/FFmpeg-Builds, checked
  against a fixed SHA-256, about 128 MB on disk in `%LOCALAPPDATA%\larpercord\ffmpeg`. "Choose FFmpeg
  folder…" there takes a "shared" FFmpeg build you already have, and when FFmpeg isn't found the page
  says why (a static `ffmpeg` on PATH without the libraries, a version the app doesn't use, a library
  that didn't load). It also animates old Tenor GIFs that only exist as MP4.
- **Media**: spoilers and sensitive media stay covered until you click, with nothing downloaded before;
  expired Discord image links are refreshed on their own; voice messages have a player with a waveform,
  and the microphone button in the message box (`Ctrl+Shift+R`) records one and sends it as a real Discord
  voice message, with its length and waveform (as an .ogg file where voice messages aren't allowed);
  audio files (.mp3, .ogg, .wav, .flac, .m4a…) play in the conversation, with the whole file's waveform
  as the seek bar, 1×/1.5×/2× speed and small bars that dance while it plays (Opus, MP3 and WAV with
  nothing installed, the rest through FFmpeg); long GIFs play every frame, and a star on any GIF, video
  or picture adds it to your favorites, whose tab in the GIF picker opens instantly with every GIF playing
  from a small clip kept in `~/.cache/larpercord/gif-favorites` (`%LOCALAPPDATA%\larpercord\gif-favorites`
  on Windows; 50 MB cap, removed by Clear cache). The picker is a mosaic with each GIF in its real shape,
  zooms from 2 to 6 columns (**−**/**+** or Ctrl + mouse wheel) and has a bigger view over most of the
  window (Esc goes back).
- **Export and save**: right-click a conversation → More → Export Conversation… writes it as HTML (one page that opens
  offline), Markdown or JSON from what's already on your computer, with nothing requested from Discord.
  Right-click an image, video or file → Save… or Save to Downloads keeps the original file.
- **Proxy** (HTTP, HTTPS, SOCKS5, SOCKS5h; Tor at `socks5h://127.0.0.1:9050`), with separate fields for
  the address, port, login and password, for media from outside Discord or for everything except voice
  calls, which always connect directly (Settings → Network). The sign-in screen has it too ("Connect
  through a proxy") and offers it when it can't reach Discord.
- Grouped messages, day separators, "pending" sends confirmed by the server,
  a typing indicator, smooth scrolling with a virtualized list.
- **Motion that costs nothing at rest.** New messages fade in, reactions pop, images fade in as they load,
  the active tab and the server pill slide on a spring, popups close with the reverse of their opening and
  the speaking ring pulses with the voice. Each animation runs only while something changes; themes pick
  the curve and the speed (`metrics motion-style= motion-speed=`), and Reduce motion turns it all off.

<div align="center">

![Right-click menu, profile, text selection and action bar](docs/interactions.png)

![Settings](docs/settings.png)

</div>

## Built-in themes

All of them have **light and dark modes** and **their own options** in Settings → Appearance.

| Theme | Idea | Exclusive |
|---|---|---|
| `classico` | the layout everyone knows, in pywal's colors (or the default palette) | server banner |
| `vidro` | translucent cards with the compositor's blur (Linux) | light reflection on the cards |
| `terminal` | tmux + IRC; in light, dot-matrix printer paper | CRT effect, ASCII logo, green phosphor |
| `subsolo` | underground hacking terminal, acid green and scanlines | horizontal rack, ultraviolet, ASCII logo |
| `orbital` | a flight console among the stars, with numbered systems | star field and orbits in the background, command composer, server strip in the footer |
| `editorial` | a printed magazine on grainy paper, masthead between rules and an index on the right | inverted layout, serif conversation, colophon |
| `bolhas` | a messenger with chat bubbles | "Delivered ✓✓" and a typing bubble |
| `zen` | one central column, larger letters | navigation hides itself |
| `papel` | a notebook with an index in the margin and serif titles | ruled sheet with a red margin |
| `escritorio` | a work tool, dark sidebar | top bar with search and help |
| `cupertino` | a Mac-style desktop: wallpaper and a floating window | working traffic lights, translucent sidebar, Dock with magnifier, bubbles |

## Install

**Download:** [Linux](https://github.com/RshaCuDeVidro/larperCord/releases/latest/download/larpercord-linux-x86_64) · [Windows](https://github.com/RshaCuDeVidro/larperCord/releases/latest/download/larpercord-windows-x86_64.zip) · [all versions](https://github.com/RshaCuDeVidro/larperCord/releases).

On Linux, make the file executable and run it: `chmod +x larpercord-linux-x86_64 && ./larpercord-linux-x86_64`. It can keep that name: an update replaces that same file. Keep it in a folder you own, like `~/.local/bin`, so it can update itself.

On Windows, unzip it and open `larpercord.exe` in the `larperCord` folder. Since 0.6.7 it's a single file, with SDL3, libcurl and OpenSSL inside. Unzip it somewhere you can write to, not `C:\Program Files`, so it can update itself. It isn't code-signed yet: if SmartScreen says "Windows protected your PC", click **More info**, then **Run anyway**. On the releases page, take the zip: the loose `.exe` there is for the updater and the install script, and the DLLs only for versions before 0.6.7 updating themselves.

The Linux build runs on distros from about 2022 onward (glibc 2.34 or newer). SDL3, libcurl and OpenSSL come inside it. FreeType, fontconfig, libwebp, Opus and zlib come from the system, and a desktop distro usually has them already. Before each release it's opened in Ubuntu 22.04 and 24.04, Debian 12 and 13, Fedora, openSUSE and Arch containers, in demo mode with no GPU.

On a Wayland desktop, the app connects natively through SDL3; XWayland is not required. For window decorations on GNOME, install your distro's `libdecor` package and its decoration plugin. To force a backend, run `SDL_VIDEO_DRIVER=wayland larpercord` or `SDL_VIDEO_DRIVER=x11 larpercord`. Add `--stats` to see the selected video driver and renderer. The installer provides `dev.larpercord.desktop` for the launcher icon.

Developers can check native Wayland at 1× and 2× scale, backend overrides and X11 fallback with `python3 tools/qa_wayland.py zig-out/bin/larpercord` after building (requires Weston, Xvfb and Python 3). This runs a separate headless compositor with demo data and no GPU or Discord account.

GitHub Actions builds the Linux file from this repository's code. With the GitHub CLI you can check it: `gh attestation verify larpercord-linux-x86_64 --repo RshaCuDeVidro/larperCord`. The Windows files have no attestation yet, so compare them with `SHA256SUMS` from the same release. In PowerShell, in the folder with both files (`True` means it matches):

```powershell
(Get-FileHash .\larpercord-windows-x86_64.zip).Hash -eq ((Select-String 'larpercord-windows-x86_64.zip' .\SHA256SUMS).Line -split '\s+')[0]
```

On Linux, `sha256sum -c --ignore-missing SHA256SUMS` does the same.

Or use a script:

**Linux** (x86_64, no sudo: the program in `~/.local/bin`, plus a menu entry and an icon):

```bash
curl -fsSL https://raw.githubusercontent.com/RshaCuDeVidro/larperCord/main/install.sh | sh
```

**Windows 10/11** (for your user, no administrator: the program in `%LOCALAPPDATA%\Programs\larperCord`, plus a Start menu entry), in PowerShell. It closes larperCord first if it's open:

```powershell
irm https://raw.githubusercontent.com/RshaCuDeVidro/larperCord/main/install.ps1 | iex
```

Both download the latest [release](https://github.com/RshaCuDeVidro/larperCord/releases) and check it against `SHA256SUMS`, after checking the release's signature on `SHA256SUMS` (the same Ed25519 key the app's updater uses) when OpenSSL 3 is installed (on Windows, the one on `PATH` or Git for Windows'); without it they print the `gh attestation verify` command instead. On Linux the script lists any system library that's missing. On a distro older than 2022, [build from source](#building). After that, the app updates itself: Settings → Updates. Running a script again also installs the newest version.

To remove it: `curl -fsSL https://raw.githubusercontent.com/RshaCuDeVidro/larperCord/main/install.sh | sh -s -- --uninstall` on Linux, or in PowerShell `& ([scriptblock]::Create((irm https://raw.githubusercontent.com/RshaCuDeVidro/larperCord/main/install.ps1))) -Uninstall`. That keeps your settings. With `--purge` (Linux) or `-Purge` (Windows) instead, it also deletes the settings, the cache, the downloaded FFmpeg, your sounds and the saved accounts. To delete all of that and keep the app installed, use Settings → Advanced → "Delete all data…".

## Connecting your account

The token is **never** in the code, in a log or in an error message, and it's wiped from memory on
exit. On Linux and Windows, the simplest way is the sign-in screen: paste the token and keep "Remember"
on. Or skip the token: "Sign in with QR code" shows a code to scan with the Discord app on your phone
(your avatar → Scan QR Code); after you confirm on the phone, the token arrives encrypted to a key made
for that one attempt and is saved the same way. Or "Sign in with email and password" opens Discord's own
login page in a small window of its own (email, password, captcha and two-factor code all stay on
Discord's page); once you're in, it closes and the token is saved the same way. That window needs
WebKitGTK on Linux (`webkitgtk-6.0` on Arch, `libwebkitgtk-6.0-4` on Debian and Ubuntu, `webkitgtk6.0`
on Fedora; `webkit2gtk-4.1` also works) and WebView2 on Windows (it comes with Windows 10 and 11). The
same window shows hCaptcha when Discord asks for one while you use the app (joining a server, a friend
request), and the request then goes again with the answer. The app looks for the token in this order:

1. The `LARPER_TOKEN` variable, which is never saved.
2. The accounts saved with "Remember", starting with the last one used. Each has its own entry in the
   system's safe storage: the keyring on Linux (`service larpercord-account account <ID>`), Credential
   Manager on Windows (`larperCord/account/<ID>`). Without it, the token goes in
   `~/.config/larpercord/tokens/<ID>` with `chmod 600` on Linux, or `%APPDATA%\larpercord\tokens\<ID>`
   on Windows.
3. On Linux only, the older single entry, which you can still create by hand:
   ```bash
   secret-tool store --label='larperCord' service larpercord   # paste the token when asked
   ```
   or the file `~/.config/larpercord/token`, which must be `chmod 600`.

The list of saved accounts (only ID, name and avatar) is in `~/.config/larpercord/accounts` on Linux
and `%APPDATA%\larpercord\accounts` on Windows, and they appear in the user menu for switching.

To use `LARPER_TOKEN` for one run without saving it anywhere, in bash or zsh:

```bash
read -rs LARPER_TOKEN && LARPER_TOKEN="$LARPER_TOKEN" larpercord
```

In PowerShell (use the folder where you unzipped it if you didn't use the install script). The last
line clears the variable from the window; the app already has its own copy:

```powershell
$env:LARPER_TOKEN = [Net.NetworkCredential]::new('', (Read-Host 'Token' -AsSecureString)).Password
& "$env:LOCALAPPDATA\Programs\larperCord\larpercord.exe"
Remove-Item Env:LARPER_TOKEN
```

The variable only counts when the app starts: if larperCord is already open, even only in the tray,
quit it first (**Quit** in the tray icon's menu).

`--demo` forces demo mode even with a token. Video and screen sharing were only tested with
synthetic sources so far, not against the real Discord. Channels
without access only show a notice. Notifications go through `notify-send` on Linux (from libnotify)
and through the tray on Windows, and clicking one doesn't open the channel yet. Voice uses the
system's audio backend through SDL3 and only starts its thread when you join a call.

## How it stays light

No magic, just many small decisions:

1. **It sleeps when nothing happens.** The loop waits in `SDL_WaitEvent`. Network, file changes (inotify
   on Linux, folder notifications on Windows) and the clock wake the app with events. No animation, no redraw. A frame that comes out the same as the last one
   never reaches the GPU, and a mouse just moving asks for fewer frames.
2. **No browser.** Everything is drawn with Dear ImGui's `ImDrawList` on top of SDL_Renderer.
3. **Fonts are mapped, not copied.** Each font file is one memory map (`mmap` on Linux, `MapViewOfFile`
   on Windows) shared by every weight and family. Only the pages read stay in RAM. (Loading 4 weights of
   Inter + emoji the naive way cost about 90 MB.)
4. **Only the video driver it needs.** On Linux machines with only an NVIDIA GPU, glvnd also loaded
   Mesa + LLVM (about 23 MB) for nothing. The app detects that and avoids it.
5. **Markdown is parsed once**, when the message arrives. The UI only lays out the
   spans, with a **height cache per width**.
6. **A virtualized list**: binary search for the first visible item, then draw only the screen.
7. **Memory has ceilings**: 1,500 messages per channel and, by default, 2,000 in total (Settings → Performance changes it), with old ones freed. A picture
   not drawn for a minute leaves memory, GIF frames included. In the tray, the window, the renderer (the GPU context) and every texture go away at once
   and the memory goes back to the system; only small pictures that were on screen stay, as pixels, so the window comes back whole. After a minute
   minimized, images leave memory too, except those small ones.
8. **On Linux, fontconfig gets freed** after fonts are resolved (`FcFini` + `malloc_trim`). Windows has
   no fontconfig: fonts are opened straight from `C:\Windows\Fonts`.
9. **No blinking cursor**: a cursor blinking on its own would keep the CPU awake.
10. **A lean binary**: a release build without debug symbols. The Linux file is about 16 MB with SDL3, libcurl and OpenSSL inside, built with only the parts the app uses and no exported symbols, and about 10 MB built against the system's copies. On Windows they are inside the single `.exe` too (since 0.6.7). The biggest texts inside it (the Japanese and Russian translations, the changelog, the emoji table) go in compressed and only open when needed.

## Building

On Linux you need **Zig 0.17**, **SDL3**, **FreeType**, **fontconfig** and **libcurl** (with WebSocket, 7.86+).
Recommended fonts on Linux: Inter, JetBrains Mono and Noto Color Emoji (fontconfig picks substitutes if one is
missing). On Windows the app uses Segoe UI, Consolas and Segoe UI Emoji.
Optional: **FFmpeg 7, 8 or 9** (libavformat 61–63) to play video inside the app; any other version
is ignored and the video opens in the browser.

```bash
# Arch
sudo pacman -S zig sdl3 freetype2 fontconfig curl inter-font ttf-jetbrains-mono noto-fonts-emoji

zig build -Doptimize=ReleaseFast
./zig-out/bin/larpercord --theme vidro
```

The Windows build is made from Linux. `tools/windows_deps.sh` downloads SDL3, curl, OpenSSL, FreeType, Opus,
zlib and libwebp for Windows, at fixed versions with checked hashes:

```bash
tools/windows_deps.sh && zig build -Dtarget=x86_64-windows-gnu
```

`zig-out/bin/` then has `larpercord.exe` with `SDL3.dll`, `libcurl-x64.dll` and `libcrypto-3-x64.dll`: copy the
four together. The release is the single `.exe` instead: `tools/windows_static_deps.sh` (after `tools/windows_deps.sh`)
compiles OpenSSL, curl, nghttp2 and brotli for it, and `-Dsingle-exe=true` links them, so the connection looks like Chrome's. Windows needs no fontconfig and no extra fonts: the app takes Segoe UI, Consolas, Georgia and
Segoe UI Emoji from `C:\Windows\Fonts`.

| Command | |
|---|---|
| `zig build test` | tests (KDL, colors, layout, markdown, Store, built-in themes, settings) |
| `tools/snapshots.sh` | generates the screenshots in `docs/` without opening a window |
| `tools/membench.sh 60` | measures RAM and CPU for each theme and fails over 60 MB |
| `tools/membench.sh --ci` | without a window (what CI runs): each theme's anonymous RAM against the last release's, in `tools/membench-base.txt` |
| `tools/ram_conta_grande.sh BIN` | RAM and CPU for a few minutes of use of a fake 52-server, 2,450-channel account, part by part (QA build with `-Dqa=true -Dqa-rede=true`; no account and no network) |
| `tools/tls_check.sh` | compares the app's TLS and HTTP/2 fingerprint with Chrome's, without a token |
| `tools/qa_quadros.py BIN [--slow]` | checks frame skipping and hidden-window memory with a real window in Xvfb |
| `zig build web -Demscripten=DIR` | the browser demo in WebAssembly ([how](tools/web/README.md)) |

```
larpercord [--theme NAME] [--demo] [--settings] [--list-themes] [--no-live] [--shot FILE.png] [--stats] [--version]
```

On Windows, `larpercord.exe` has no console window, so `--help`, `--list-themes`, `--stats` and `--version` print
nothing in a terminal. To see their output, send it to a file (`--version` writes to standard output: use
`-RedirectStandardOutput` for it):

```powershell
Start-Process .\larpercord.exe -ArgumentList '--list-themes' -RedirectStandardError out.txt -Wait; Get-Content out.txt
```

On both systems, options like `--theme` only apply when larperCord isn't running yet: if it's in the tray, a
second start just brings its window back.

Shortcuts: `Ctrl+K` palette · `Ctrl+,` settings · `Ctrl+I` inbox · `Ctrl+Shift+S` saved · `F2` next theme · `Ctrl+Tab` tabs ·
`Alt+1…9` · `Ctrl+W` closes a tab · `Ctrl+Click` opens a channel in a new tab · `↑` edits your last
message · `Esc` cancels a reply or edit · `Ctrl+C` copies the selection · `Ctrl+Shift+M` mute ·
`Ctrl+Shift+D` deafen · right-click on everything. [All shortcuts →](https://rshacudevidro.github.io/larperCord/guide/shortcuts.html)

## Architecture

```
src/
  core/       plain data, no window: types (snowflakes), Store, markdown, events
  net/        real (Discord) and demo gateways, each on its own thread, plus the queues
  theme/      KDL parser, colors, theme loader, layout engine, manager + file watcher
  ui/         components, rich text, palette, settings, animations
  platform/   window, renderer, "wake the loop"; the only place that knows SDL
themes/       the built-in themes (also compiled into the binary)
third_party/  Dear ImGui 1.93 + dear_bindings (C), with a small patch for bitmap emoji; GNU FriBidi;
              dr_mp3 + dr_wav (audio attachments); RNNoise and SpeexDSP (the mic's noise suppression
              and echo cancellation); mimalloc (only with -Dmimalloc=true)
```

The flow is **UI → `Action` → app → `Command` → gateway → `Event` → Store → UI**.
The UI never changes data directly: it only reads the Store and asks for actions. That's why
swapping the fake gateway for the real one doesn't touch the UI.

## Roadmap

- [x] Real gateway (WebSocket, heartbeat, reconnects) and REST respecting the rate limit
- [x] Session RESUME and zlib-stream
- [x] Presences, members and server/channel events (GUILD_CREATE, CHANNEL_*)
- [x] Images: avatars, attachments and custom emoji with a fixed-size cache
- [x] Per-channel permissions (a padlock on what you can't read), threads and forums
- [x] Windows 10/11
- [x] System tray, signed self-updates and install scripts
- [x] Open from the saved servers, channels and messages, then sync when Discord answers
- [x] Native notifications through D-Bus on Linux
- [x] Voice (DAVE/MLS + Opus)
- [x] Calls in DMs and groups
- [x] Rich Presence: show the game you're playing, off by default
- [x] "Playing …" for games without Rich Presence, found by their running program, off by default
- [x] Automatic game detection from Discord's list of games, like the desktop app, off by default
- [x] "Listening to Spotify" from the Spotify app on your computer, off by default
- [x] Moderation: kick, ban, timeout, and server mute and deafen
- [x] Server and role settings
- [x] Bot buttons, menus, forms and slash commands
- [x] Arabic and Hebrew, and fonts for any script
- [x] Windows as a single `.exe`
- [x] Sign in with a QR code, or email and password, without pasting a token
- [x] Video in calls: cameras, watching Go Live streams and sharing your screen
- [x] A soundboard into your microphone, and Discord's soundboard
- [ ] A software backend (`wl_shm`, no GPU) to get to about 15–20 MB
- [ ] Theme components written in Lua (sandboxed)

**Next**

- [ ] LarperKit, a shared UI library, under the app (0.9)
- [ ] More powerful plugins: more events, read-only access to servers, members and calls, buttons in the app's own UI, and building plugins from blocks without code
- [ ] A texture atlas for avatars and emoji
- [ ] A better theme editor

## License

larperCord is licensed under the [GNU General Public License v3.0](LICENSE) (`GPL-3.0-only`). Third-party code keeps its own license, in each folder of `third_party/`: Dear ImGui and dear_bindings are MIT, RNNoise and SpeexDSP are BSD, GNU FriBidi is LGPL-2.1 or later, dr_mp3 and dr_wav (dr_libs) are public domain or MIT No Attribution, mimalloc is MIT, and the headers of nv-codec-headers (NVIDIA's codec APIs, FFmpeg's copy) and libva are MIT. The logos of connected accounts on profiles come from Simple Icons (CC0-1.0), as a small font in `third_party/simple-icons/` (`tools/gen_logos_conexoes.py`); the logos are trademarks of their owners. The file
`third_party/imgui/misc/freetype/imgui_freetype.cpp` has changes marked with `[larperCord]`.
