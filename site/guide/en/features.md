# Feature tour

Everything here works in demo mode, except where it needs the real network. For what's missing or partial, see [Status and roadmap](page:status).

## Conversations

- **Messages**: send, edit (`↑` in an empty box edits your last one), delete, and pending messages confirmed by the server. Messages are grouped, with day separators.
- **Replies**, with the little curve and a click that jumps to the original. "@ ON / @ OFF" in the reply bar chooses whether the author gets pinged, and a reply to a message with no text shows what it had (a file, a sticker, a voice message, a poll).
- **Send options** next to the GIF button: a silent message (or `@silent ` at the start), no link previews, or no pings. Each file in the upload tray can be a spoiler and have alt text.
- **Reactions**, an emoji picker and a hover action bar on every message. Right-click a reaction, or use View Reactions, to see who reacted.
- **Right-click menus** on messages, people, channels and servers keep the most used actions on top and group the rest in submenus that open on hover or with a click: React ▸, Save ▸ (save, remind, pin), Notifications ▸, Friendship ▸, Voice ▸, Moderation ▸, Manage ▸, Copy ▸, More ▸ and Plugins ▸. A group with a single entry shows that entry instead. Settings → Features → "Menus with submenus" turns them off and brings back the single list.
- **Polls**: vote, remove your vote or see the results first, and click an answer to see who voted for it.
- **Text selection** across several messages with the mouse, then `Ctrl+C`.
- **Multi-line composer**: wraps long text and grows up to 10 lines. `Enter` sends and `Shift+Enter` adds a line. Arabic and Hebrew you type show in the right order and line up to the right, like in sent messages, and the cursor, clicking, selecting, `Backspace`, `←` and `→` follow the text on screen.
- **Long messages**: past your account's limit (2000 characters, 4000 with Nitro), **Send as N messages** above the box sends the text in several parts, cut between paragraphs, then lines, sentences and words. A code block is only split when there's no other way, and then it's closed and reopened with its language; bold, underline, strikethrough and spoilers are closed and reopened too. The parts go in order, each after the previous one is confirmed, waiting out slowmode. From 80% of the limit a counter (`1850/2000`) shows above the box, red when it's over.
- **Formatting bar**: select text in the box and a bar appears above it with bold, italic, underline, strikethrough, spoiler, inline code, code block, quote and link. The same button takes the formatting off.
- **Spellcheck**: misspelled words in the box get a red squiggle once you stop typing; right-click one for the dictionary's suggestions or **Add to dictionary**. Code, links, mentions and emoji are skipped. Linux uses Hunspell with your installed dictionaries (Settings → Chat says which package to install when there's none); Windows uses its own spell checker.
- **Mention button**: the **@** on the hover bar of someone else's message puts a real mention of them in the box, at the cursor.
- **Color swatches**: a color code in a message (`#ff5500`, `#f50`, `#ff550080`, `rgb(255, 85, 0)`, `rgba(…)`, `hsl(…)`) gets a small square of that color in front of it, in plain text, inline code and code blocks. Hover it to see the color as hex and rgb; click it to copy the code. Issue numbers and years (`#123`, `#2024`) need a letter from a to f to count, and a code stuck to a word, an address (`page#abc`) or a channel name is left alone. Settings → Features → Color swatches turns it off.
- **Hide the message box icons** (off by default): the microphone, send options, GIF and emoji buttons go behind a single button at the end of the box, so the text gets the room. Click it to slide the row out; a click outside it or on one of its buttons hides it again, and with **Show them while hovering the box** (Settings → Chat) the row shows whenever the mouse is over the box. Shortcuts keep working.
- **Caption a GIF**: the **Aa** button on a GIF in the picker (top-left, on hover) opens a dialog with a live preview in four modes: **Meme** (top or bottom caption bar), **Cutout** (classic top speech-bubble cutout with a curved tail, works with or without text), **Bubble** (curved comic speech bubble with drop shadow; drag the bubble to move it or click the GIF to aim the tail), and **Top/Bottom** (Impact-style text with outline). **Customize** opens quick style presets, font size, alignment, CAPS, stroke width, custom colors, and GIF effects (0.5×–3× speed, Reverse, Boomerang, and Flip H). **Send** makes a real animated GIF (each frame with its own palette, looping) and uploads it to the open channel like any attachment, replying if the box was replying. Over 10 MB, it shrinks the picture and then drops frames, and says what it changed. A GIF that only exists as MP4 needs FFmpeg. Settings → Features turns the button off.
- **Text-to-speech**: `/tts text` sends a message to be read aloud, and messages that arrive that way are read in the system voice (Settings → Accessibility → Text-to-speech: never, the current channel or all channels, your own too, voice, speed and volume). **Read Aloud** in a message's menu reads any message. Linux uses espeak-ng (or speech-dispatcher); Windows, its SAPI voices.
- **Report Message…**: in the menu of someone else's message, Discord's own report flow (its screens, choices and boxes, then **Submit Report**). Nothing goes out before that click.
- **Drafts** per channel: unsent text comes back when you return to the channel, even after closing the app.
- **History** loads as you scroll up, without jumping the screen, on a virtualized list.
- **System messages**: joins, calls, pins, boosts.
- **Message log** (optional): deleted messages stay on screen, marked, and edits keep the original. Local only.
- **Messages that delete themselves**: **Delete After…** in your own message's menu (5 min, 1 h, 8 h, 24 h or 7 days), or **Delete after** in the send options for the next message. An hourglass with the time left shows on the message, and **Cancel Self-Destruct** is in the same menu. The app deletes it on time with the window open, minimized or in the tray; if it was closed at that moment, it deletes as soon as it's connected again. One that's already gone is dropped quietly (the debug log says so). The list is kept per account, on this computer only.
- **Send later**: **Send later…** in the send options next to the GIF button schedules what's in the box: in 30 minutes, in 1 hour, tomorrow at 9:00, or a date and time you pick or type (`18:30`, `9pm`, `2h`, `tomorrow 9:00`, `12/25 2pm`), in your language's date order and your 12/24-hour setting. While disconnected, **When connected** sends it as soon as the connection is back. Discord doesn't schedule messages for users, so larperCord sends it on time while it's open and connected, the same way as pressing Enter. If the app was closed or offline at that time, it doesn't send late on its own: a notice asks about each one (send it now, pick another time or cancel it). One Discord refuses (no permission, slowmode, a deleted channel, a session that's no longer valid) stays in the list with the reason. A strip above the box shows how many are scheduled in that channel, and the **Scheduled** tab next to saved messages lists them all, to edit the text or the time, send now or cancel. Text only (no attachments); the list is kept per account, on this computer only. Settings → Features → Send later turns it off: the scheduled ones stay saved, paused.
- **What changed in an edit**: when someone edits a message the app had already seen, hover "(edited)" to see the last edit word by word, removed words struck through in red and added ones underlined in green, and click it for every version kept (the last 3, in memory only). A message the app never saw before the edit just says "(edited)", as before.

## Threads and forums

- **Threads** sit under their parent channel, collapsible and with unread counts. They open like any conversation, with tabs, split view, drafts, cache and search.
- The message that started a thread shows a card with the message count and the last activity. Creating, joining and leaving threads, and the archived ones, are in the menu.
- **Edit Thread…**, in its menu or by clicking its title, changes the name, a forum post's tags and auto-archive; archiving and locking are one click. Only what you're allowed to do appears. The threads panel has a **Private** tab with archived private threads.
- **Forums and media channels** show their list of posts instead of a conversation, with local search, sorting by activity, more pages on demand and **New Post** with title, tags and text.
- Permissions come from the parent channel, and the member list shows who's in the thread.

![A thread open as a conversation](shot:f-threads)

![A forum's list of posts](shot:f-forum)

## Emoji and autocomplete

- **Custom emoji** show as images, animated ones too, large when a message is only emoji, and in reactions. PNG, APNG and GIF **stickers** show as images, and the GIF picker's **Stickers** tab sends them.
- **The picker** has the full Unicode list, search in Portuguese and English, recents and your servers' emoji, and it warns when an emoji needs Nitro.
- **Nitro emoji and stickers as images** (Settings → Chat, off by default): without Nitro, an animated emoji or one from another server goes as a link to its image on Discord's CDN, which Discord shows as the picture (alone in a message, only the picture shows), and a sticker from another server, or from a server that lost its boosts, goes as an attached image of up to 160 px (an animated PNG becomes an animated WebP). It only covers what Nitro would unlock: emoji and stickers the channel or server blocks (outside emoji or stickers not allowed, emoji kept for some roles, no embedded links or no attachments in the channel) stay locked, and the picker says why. Reactions still need Nitro.
- **Favorite emoji**: the star on an emoji under the mouse in the picker (or right-click it) adds it to your account's favorites, the same list Discord shows on your other devices, and they sit in a **Favorites** row at the top of the picker.
- **Autocomplete**: in the text box, `@`, `#`, `:ab` and `/` open a list (`/` lists the slash commands of the server's bots and of your apps). Use the arrows, then `Tab` or `Enter`, `Esc` or a click. Names with spaces become real mentions when you send.
- **Super Reactions**: **Add Super Reaction** in a message's menu, the **Super** button at the top of the picker when reacting, or **Super React** at the bottom of the who-reacted list. They get a chip of their own in Discord's color for them, and one that arrives while you're looking bursts into sparks (not with Reduce motion). Discord only takes them from Nitro accounts or with super reactions left, and its reason shows when it refuses.
- **Data saver** shows custom emoji as `:name:` and downloads nothing.

![The emoji picker](shot:f-emoji)

![Autocomplete in the text box](shot:f-autocompletar)

## Reading and pins

- **Read state synced with Discord**: unreads and mentions are right when you open the app, and reading on another device clears them here. Read confirmations work like the official client's, at most one per channel every 3 seconds, and none on its own while the window is unfocused.
- **Mark as read** per channel and per server, and **mark as unread** from any message.
- **The new messages line** comes with a button that jumps to the first one. Channels open at the first unread, which you can turn off in Settings → Chat.
- **Pinned messages**: the pin icon in the header, and pin or unpin from the menu. Jumping to any old message loads the history around it, with **Jump to present** to come back. The pins panel loads more than 50 with **Load more**.
- **Discord links open in the app**, including `ptb.` and `canary.` ones. Invites become a card with the server and its members and a **Join** button. Joining warns first that joining or leaving many servers quickly is the most common reason third-party client accounts get locked.
- Clicking `@someone` opens their profile, clicking `#channel` opens the channel, and hovering a timestamp shows the full date.

![The pinned messages panel](shot:f-fixadas)

## Markdown

**Bold**, *italic*, ~~strikethrough~~, `code`, spoilers, `<@id>` and `<#id>` mentions, links and color emoji. Code blocks get highlighting in the theme's colors from the block's label (zig, c/cpp, js/ts, py, rust, go, sh, json, lua, java/kotlin, c#, diff) and a **Copy** button. Optionally, a live preview sits above the composer while you type.

Also: `#`, `##` and `###` headings, `-#` small text, `>` and `>>>` quotes, lists, and `[text](url)` links that show the real address on hover. Code blocks with more than one line have line numbers (they stay out of what you copy). While you type a block, a [language server you choose](page:lsp) can point out errors.

## Bots and cards

Bots and webhooks carry a BOT tag next to the name, with a check mark for verified bots. Each webhook message keeps the name and picture it was sent with, and its card has no "Message" box, since a webhook isn't an account.

Embeds and Discord's newer component messages show text, thumbnails, separators, galleries, files and link buttons. Text in them can be selected and copied with Ctrl+C. Forwarded messages appear as cards.

Buttons and select menus talk to the bot, with a loading indicator and "This interaction failed" when it doesn't answer. Bot forms (modals) open in the app, and typing `/` opens a panel for a slash command's subcommands, options and files. Replies only you can see say so and can be dismissed. App commands in the right-click menu and files inside bot forms aren't supported yet.

## Media

- **Images** and **GIFs**, with a fixed-size cache, full-screen view, and upload by picker, drag and drop or `Ctrl+V`. WebP and animated PNG are decoded too. Long GIFs play every frame, and the star on any GIF, video or picture in the chat adds it to your favorites, saved the way Discord saves them (a Tenor or Giphy GIF under its page link, an attachment under its file).
- **GIF picker**: Trending, search, Favorites and Stickers. GIFs sit in a mosaic like Discord's, each one as tall as its real shape, and only the ones on screen load and play (with the window focused; with Reduce motion, only the one under the mouse). **−** and **+** next to the search box, or Ctrl + mouse wheel, zoom from 2 to 6 columns, kept in the settings. The button next to them opens a bigger view over most of the window, with more columns and the same search; the button or Esc go back.
- **Spoilers and sensitive media** stay behind a cover until you click, with nothing downloaded before. Images whose Discord link expired are refreshed on their own.
- **Voice messages** have a player with a waveform to seek. Recording them isn't supported yet.
- **Embeds** as cards: color, author, title, description in markdown, fields, image, thumbnail and footer.
- **Video in the chat** for attachments and direct `.mp4`/`.webm` links, through FFmpeg 7, 8 or 9, which is only loaded on the first play. On Linux it's your system's FFmpeg (older distros ship an older one, which is ignored). On Windows, Settings → Chat → **Download FFmpeg** downloads and installs it (about 80 MB, checked against a SHA-256), or the app uses FFmpeg DLLs it finds next to `larpercord.exe` or in any `PATH` folder. On both systems, **Choose FFmpeg folder…** in the same place takes a "shared" FFmpeg build you already have, and when FFmpeg isn't found the page says why: a static `ffmpeg` on `PATH` without the libraries (what winget, choco and gyan.dev install), a version the app doesn't use, or a library that didn't load and the system's reason. Play and pause, a progress bar and sound, up to 854×480 at about 30 fps. Off-screen video pauses, and 30 seconds later everything is released. Without FFmpeg, it opens in the browser.
- **Data saver**: images, avatars and attachments only download when you click.
- **Save to disk**: right-click an image, GIF, video or file (or use the buttons in the full-screen view) → **Save…** or **Save to Downloads**. It keeps the original file, not the reduced preview, with a new name if one already exists.
- **The full-screen view** goes through the other images of the conversation with the arrows on screen or the `←` `→` keys, with "3 / 12" at the top, and has **Copy Link** and **Search the web**: a reverse image search in your browser (Google Lens, Bing, Yandex or TinEye, chosen in Settings → Features). Only the image's address goes to that site, and only when you click.
- **Inside a .zip**: **See contents** on a .zip in the chat downloads only the end of the file, where the zip keeps its list, and shows the folders and files with their sizes. **Download** on one file saves just that file, fetching only its piece. Stored and deflate files work; zip64, encrypted files and other compression methods are named instead.

## Finding things

- **Command palette** (`Ctrl+K`, or `Ctrl+Shift+P` for actions first): fuzzy search over channels, DMs, servers, themes, status, settings pages and every toggle.
- **Search** (`Ctrl+F`): answers on every keystroke from a local index of the messages already on your computer (the ones in memory and in the message cache), with no internet. In a server it searches only that server, shown as an "in:" chip in the box; remove the chip (its × or Backspace on an empty box) to search every server and your DMs. Enter also asks Discord, which has the whole history, and so does a one-second pause while typing (Settings → Features → "Search Discord as you type"); its results join the local ones, each message once. Discord searches one server at a time, and the panel says so when you search everywhere. `from:` and `mentions:` are a person, not a name: when two people share a name, the suggestions show both (with "you", "BOT" or their @username) and nothing goes to Discord until you pick one. Results jump to the message.

| Filter | Finds |
|---|---|
| `from:name` | messages by that person |
| `in:channel` | messages in that channel |
| `mentions:name` | messages that mention that person |
| `has:link` | messages with a link |
| `has:image` | messages with an image (`has:imagem` also works) |
| `has:file` | messages with a file (`has:arquivo` also works) |
| `has:video`, `has:sound` | messages with a video or a sound |
| `before:`, `after:`, `during:` | messages from those dates (`2026-11-06` or `06/11/2026`) |
| `"exact phrase"` | that phrase |

Search ignores case and accents, so `nao` finds `não`, and while you type the last word counts as the start of a word, so `hypr` finds `hyprland`. `pinned:`, `has:embed` and `has:sticker` only work in Discord's search (Enter).

- **Text inside images**: with [Tesseract](https://github.com/tesseract-ocr/tesseract) installed, Settings → Privacy → "Find text inside images" (off by default) reads the images the chat already downloaded, one at a time while the app is idle and you're not in a call, and search finds their text. A result found in an image shows its name and the text around the match (`🖼 print.png · …Internal Server Error`). Nothing is downloaded again for it; "Read this conversation's images", on the same page, does download the loaded ones again at a good size, on purpose. Spoilers and sensitive images are skipped. The image viewer's **Copy Text from Image** copies what's written in any image, and **Read a Region** (or the T key) reads just the rectangle you drag over it, showing the text in a card with Copy. Settings → Privacy says whether Tesseract was found, which languages are installed and how to install it (Arch `tesseract tesseract-data-eng`, Debian/Ubuntu `tesseract-ocr`, Fedora `tesseract`; the UB Mannheim installer on Windows).

- **Inbox** (`Ctrl+I`): unread DMs and mentions from every server, grouped by channel, with previews, jump to message and "mark all as read". A second tab shows recent mentions from Discord.
- **Saved messages** (`Ctrl+Shift+S`, or right-click → Save → Save Message): up to 500, with a note of up to 1,000 characters. Stored only on your computer, and nothing goes to Discord.
- **Message reminders** (right-click → Save → Remind Me…): in 20 minutes, 1 hour, 3 hours, tomorrow at 9:00, next week, or a date and time you pick, with an optional note. When one is due, a notice stays on screen until you jump to the message, snooze it 10 minutes or mark it done; the corner mascot brings it, and with the window unfocused or in the tray a desktop notification goes out (not on Do Not Disturb). A reminder that came due with the app closed shows up as overdue when it opens. The Reminders tab next to saved messages lists what's due, what's coming and what's done, with edit and delete. Only on your computer.
- **Export a conversation**: right-click a channel or DM, or the conversation's name in the header → **More** → **Export Conversation…**, as HTML (one page that opens offline, in your theme's colors), Markdown or JSON, for a range of days. It only uses what's already on your computer and asks Discord for nothing; scroll up first to include older messages. Media is optional and only copies files the app already downloaded.

## Layout

- **Tabs** for open channels. `Ctrl+Click` opens one in a new tab, and middle-click closes.
- **Split view**: "Open to the Side" in a channel's menu puts up to 3 conversations side by side, each with its own history and scroll position. The composer and header follow the focused pane.
- **Resizable panels**: drag the edge of the channel list, the member list or the panes of a split view. A double-click goes back to the theme's width. Your choice is saved, follows you between themes, and gives way when the window gets too small for the conversation; Settings → Appearance can reset it.
- **Hide the member list or status bar** in Settings → Appearance, and the conversation takes the space.
- **Server folders** from your Discord settings, updated live.
- **The DM list** keeps the most recent conversation on top, live: a message you get or send moves its DM up right away, and a DM you closed comes back when a new message arrives in it.
- **Pin DMs to the top**: right-click a DM or group DM → **More** → **Pin to Top**. Pinned ones stay above the others under a **Pinned** heading, in the order you pinned them, and **Unpin** puts them back. Saved per account on this computer only.
- **Typing in the list**: animated dots on the channel or DM row where someone else is typing, with who it is on hover. They only move while the row is on screen and stay still with Reduce motion. Settings → Chat → **Typing in the channel list** turns them off.
- **Counters** under the Direct Messages button: how many friends are online (a click opens the Online tab) and how many servers you're in. Settings → Appearance → **Counters in the server bar** turns them off.
- **Interface size** from 75 to 200% in Settings → Appearance, or `Ctrl` `+`, `Ctrl` `-` and `Ctrl` `0` from anywhere. `F11` or `Alt+Enter` toggles fullscreen.
- **Friends screen**: requests, accepting and cancelling them, starting DMs, and an **Add Friend** tab that takes a username. DMs from people who aren't your friends go to **Message Requests**, with a Spam tab, and don't notify.

## People

- **Profile card** with banner, accent color, bio in markdown, pronouns, mutual friends and servers, current game with elapsed time, and the call they're in, with a Join button.
- **Server profiles**: in a server, people show the nickname and picture they set for that server instead of the global ones, wherever they appear: messages, replies and mentions, the member list, the voice channel list, the call screen and the mixer, and the `@` list in the message box, which finds people by either name. The profile card shows the server nickname with the global name smaller underneath, plus the server bio, pronouns and banner when they set them. DMs and groups keep the global name and picture.
- **Full profile** with tabs: activity, mutual friends and servers, connections, badges and your private note.
- **Profiles like Discord's**: a profile with Nitro theme colors paints the card and the full profile in its two colors, with text that stays readable on them; profile effects play over the card when it opens and when the mouse comes back, then stop (only the still frame with Reduce motion). A server profile's own colors and effect show in that server, and the profile shows the server's badges after the global ones and each role's icon in the roles list.
- **Nameplates, styled names and server tags**: the nameplate art behind a name in the member list and the DM list, Nitro display name styles (the font always; the colors and the effect with the mouse over the row, and always in profiles) and the server tag next to the name in chat, the member list and profiles. The server owner gets a crown in the member list. Themes can tone each one down or hide it (`profile.theme`, `member.nameplate`, `name.style`, `name.tag`).
- **Where they're connected from**: a small monitor, phone, globe or gamepad next to the name in the member list and the DM list, and under the picture in profiles, in their status color; hover for the list. Settings → Appearance → **Platform icons** turns them off.
- **Last message in the server**: inside a server, the profile card and the full profile show "Last message: 3 days ago in #general", and a click jumps to it. It asks Discord's search once per person and server when the profile opens, and shows nothing where the server doesn't allow searching. Settings → Chat → **Last message in profiles** turns it off.
- **Name history**: the profile shows the names someone used before, under **Previous names**: display names, usernames and nicknames in each server, with the date each one stopped being used, and their old pictures in a row (click one to open it). The full profile adds **Who used to be called…**: type an old name and press Enter to find who used it. It only has what the app saw (names arrive with READY, messages, member lists and member updates): the first time someone shows up is the starting point, after that only changes are kept. It's an append-only file per account in the settings folder, so Clear cache doesn't touch it; Settings → Privacy → **Name history** turns it off and deletes it.
- **Messages in All Servers**, in someone's right-click menu: everything they sent in your mutual servers and your DM with them, in one list, newest first; a click jumps to the message. It uses Discord's search one place at a time with a pause in between, waits when Discord is still indexing a server or asks to slow down, and loads more as you scroll. Nothing is requested until you open it, and a server that doesn't allow searching is skipped.
- **See it bigger**: click a profile banner or picture to open it in full. A server's banner opens the same way from the channel list, and the server and user menus have View Icon and View Picture.
- **Status picker**: online, idle, do not disturb, invisible, for 15 minutes up to 3 days or until you change it, saved to your account. Click your name for a **custom status** with an emoji and when it clears.
- **Idle on its own**, like the desktop app: after 10 minutes without using the computer (Settings → Notifications → Idle: off, 5, 10, 15 or 30 minutes) you show as Idle, unless you picked Do Not Disturb or Invisible, and it comes back as soon as you use it. The status saved to your account doesn't change. While idle, or with the window hidden in the tray, Discord sends notifications to your phone. On Windows, and on Linux with GNOME, using any program counts; elsewhere only larperCord's window does.
- **Block, unblock and Add Friend** from a person's menu or profile. Settings → My Account edits your display name, pronouns and About me, with a live preview of your profile card next to the fields, and also your profile theme colors, display name style (font, effect, colors) and, from the Shop items your account owns, the avatar decoration, profile effect and nameplate. Discord refuses most of these without Nitro, and its reason shows under each one.
- **Rich Presence** (off by default, in Settings → Privacy): games that support it show what you're playing.
- **The game you're running** (off by default, in Settings → Privacy): games without Rich Presence show up as "Playing …" by their running program, from a list you pick. **Detect games automatically** adds the games on Discord's own list, like the desktop app, with the game's name and picture: the list (a few MB) is only downloaded while the switch is on, at most once a day, and compared with your running programs on your computer. Your list wins over Discord's, and Rich Presence from the game wins over both.
- **Spotify** (off by default, Settings → Privacy → Detect the local Spotify): what's playing in Spotify on your computer shows as "Listening to Spotify" with the track and the artist, next to a game. On Linux it reads Spotify's player over MPRIS (the official app, spotifyd, spotify-player or ncspot), on Windows the Spotify window title.
- **Roles**: member list by role with real colors, and giving or removing roles when you have permission.

![A profile card in a server: the server nickname, with the global name underneath](shot:f-perfil-servidor)

## Attention

- **Alert words** count as mentions. Up to 64 words, matched as whole words, ignoring case.
- **Word filter** collapses matching messages behind a click, and they never notify.
- **Ignore** hides someone's messages without blocking them, saved to your Discord account. People ignored before 0.6.2 stay ignored on this computer only.
- **Focus mode**: for 15 minutes, 30 minutes, 1 hour or until you turn it off, only DMs and mentions notify and mark unread.
- **Desktop notifications**, only while the window is unfocused or hidden in the tray, plus taskbar flashing. On Linux they go through `notify-send` (from libnotify), and on Windows they're Windows notifications from the tray area. Muted channels never notify, and neither do messages sent with @silent. Mute and notification levels (all, mentions, nothing, suppress @everyone or role mentions) sync with your account. A notification shows the sender's photo once the chat has shown it, and **Show the message text** (off, and always in Streamer Mode) leaves only who sent it and where.
- **In-app notices** (Settings → Notifications, off by default): with the window in view and another conversation open, a DM or mention shows up in a card in the top corner; clicking it opens the message.
- **People who always notify**: their DMs and mentions notify and play a sound even in Do Not Disturb and with the conversation or server muted (@silent messages stay quiet). **Don't ring for calls from…**: a call from those people doesn't ring, pop up or notify. Both are in Settings → Notifications and in the person's menu.

## Triggers

Settings → Notifications → **Triggers** holds rules that only alert you, on this computer, when something the app already receives happens:

- a message matches: whole words separated by commas, or a regular expression (case-insensitive, checked in linear time so a bad pattern can't freeze the app), from certain people, in a channel, DM or server, with a kind of mention (me, @everyone, my role, any);
- certain people end up together in the same call (one person: they joined a call);
- N or more people are in a voice channel, or a slot opens in a full voice channel (one with a user limit);
- someone starts a Go Live, a friend comes online, N friends are playing the same game, or someone reacts to your message.

Each rule picks what to do: a desktop notification, an in-app notice (shown even with the window focused), the trigger sound, the mascot reacting, opening the channel, flashing the window, or running a program on this computer. Commands only run with **Commands in triggers** turned on; they take the program and its arguments with no shell, and `{title}` and `{text}` become the notice's text, always as a single argument. The list is ordered: the first enabled rule that matches an event is the one that alerts. Each rule has its own switch, a wait after it alerts (none, 1 minute to 1 hour) and **Only when I'm not in that channel** (looking at the conversation, or inside the call). **Test** runs the rule's actions with a sample text. **Create Trigger…** in a person's or a channel's menu starts a rule with them.

A trigger never does anything on your Discord account: no joining calls, no messages, no reactions. That's what self-bots do, and Discord bans accounts for it. With no rules, nothing is checked; right after connecting, "came online" and "playing" wait 20 seconds so everyone who was already online doesn't count.

## Channels you can't open

The app computes permission overwrites per channel the way Discord does (`@everyone`, your roles, you). A channel without access appears dimmed with a padlock and a hint, and clicking only tells you so, instead of asking the server. Voice channels you can't join get the same treatment. When you can't send, the message box says why: no permission, a locked thread, a timeout or an AutoMod quarantine. It also shows slowmode, with a countdown after you send.

## Servers and groups

With the Manage Server permission, right-click the server to edit its name, description, icon and banner.

**Server Settings…** in the server menu opens a screen like Settings, with only the tabs your role allows: Overview, Roles, Emoji, Stickers, Soundboard, Widget, Server Template, Custom Invite Link, Webhooks, Integrations, Safety Setup, AutoMod, Audit Log, Bans, Community (plus Welcome Screen & Rules and Onboarding once it's on), Members and Invites. The menu scrolls when it doesn't fit. Roles shows the list in Discord's order with the permissions grouped the same way; roles at or above your highest one have a padlock, and a permission you don't have can't be given or taken away. Changes wait in the "unsaved changes" bar until you save. Invites lists the active links with their uses and expiry, and revokes them; the Audit Log reads like "ana banned brunão — reason", filtered by user or action. Emoji and Stickers upload, rename and delete (a second click confirms). On servers at boost level 2, a role can have an icon (an image up to 256 KB or an emoji), shown next to names in chat and the member list and inside role mentions.

**AutoMod** lists the server's rules with an on/off switch each and edits them: custom keywords (with regular expressions and allowed words), spam, Discord's lists of profanity, sexual content and slurs, mention spam (with raid protection) and member profile names; the actions block the message with your own text, send an alert to a channel, time the member out or block them from interacting; and some roles and channels can be exempt. Discord's limits are checked before anything is sent, and when Discord refuses, its own reason shows. **Webhooks** lists them by channel, creates one with a name, channel and avatar, edits and deletes, and **Copy URL** puts its address on the clipboard and nowhere else (the Inspector and the debug log hide webhook tokens); **Followed Channels** lists announcement channels from other servers that post here. **Integrations** lists bots, apps and Twitch or YouTube connections; removing a bot also kicks it.

**Overview** also sets the default notifications (all messages or only @mentions), the system messages channel and what it posts (random welcome messages, sticker replies to them, boosts, setup tips), the inactive channel and its timeout, and the boost progress bar. **Safety Setup** has the verification level, the explicit media filter, the 2FA requirement for moderation (the owner only; when Discord asks for the owner's two-factor code, the [Confirm it's you](page:account#account-security) window opens and the change goes again with it, like any server setting Discord asks it for; an account without two-factor authentication is told to turn it on in My Account), raid alerts and the safety notifications channel, and pausing invites or DMs for 1 to 24 hours (invites also with no time limit). **Members** uses Discord's member search, 50 at a time with **Load More**: search by name or ID, filter by role, sort by join date, see when each person joined, their roles, a timeout or rules not yet accepted, give or remove roles below yours, and time out, kick or ban with the usual dialog. **Prune Members…** shows how many members not seen in 1 to 30 days (optionally including some roles) will be removed before you confirm; it needs Manage Server and Kick Members, or Administrator when the server requires it.

**Community** lists what Discord asks for before turning it on (verification Low or higher, the media filter on everyone, a rules channel and a channel for Discord's updates to moderators, both of which Discord can create for you) and enables it, with Administrator; once on, it sets those two channels and can disable Community. Community servers get **Welcome Screen & Rules**: the welcome screen's description and up to 5 channels, each with a description and an emoji, and rules screening with up to 16 rules (the form's other questions stay as they are). **Onboarding** (with Manage Roles too) edits the default channels, counting the ones where @everyone can send messages, and the questions, each option giving roles and channels. **Widget** turns the server widget on, picks its invite channel and copies the JSON API link and the embed code for a website. **Custom Invite Link** comes with boost level 3; without it the tab says so and still removes a leftover link. **Server Template** creates a template with a name and description, copies its discord.new link, syncs it with the server as it is now and deletes it. **Soundboard** lists the server's sounds and free slots for its boost level, uploads an MP3 or Ogg sound up to 512 KB and 5.2 seconds with a name, emoji and volume, and edits or deletes them (with only Create Expressions, just your own). Every limit is checked before anything is sent, and when Discord refuses, its own reason shows.

**Create Channel…** and **Create Category…** are in the server menu, and **Create Channel…** in a category's right-click menu. Right-click a channel → **Manage** → **Edit Channel…** for its name, topic, slowmode, age restriction, bitrate and user limit, and the Permissions tab for allow, inherit or deny per role or member (**Add Member** searches the server); a channel in a category shows whether it's synced with it, and **Sync Now** copies the category's permissions. **Delete Channel…** asks first. With Manage Channels, drag channels and categories in the channel list to reorder them or move a channel to another category (a line shows where it lands), or use **Move to Category…** in its menu; moving into a category with other permissions asks whether to sync them. The chat of a voice channel has **Join Voice** (or Leave) at the top. The "+" at the end of the server bar creates a server of your own or joins one with an invite. Any member can rename a group DM and change its icon. Deleting a thread asks for confirmation and needs Manage Threads. A server's banner appears at the top of the channel list and on invite cards.

**Explain Permissions…**, in a member's right-click menu inside a server and in a channel's Permissions tab, answers "why can't they see #channel?": pick the member and the channel and it shows Discord's math step by step, from @everyone and each role, the owner and Administrator, whether the channel follows its category, the @everyone overwrite, the role overwrites together and the member's own, to the implicit rules (no View Channel, no Send Messages, a voice channel without Connect, a timeout). It ends with yes or no for the permissions that matter in that kind of channel and the step that decided each one. It only reads what the app already has.

**Moderation**: kick, ban, time out, and server mute or deafen from a person's menu, or the ⋯ on their profile card, only when your role allows it. Kick, ban and timeout ask first and take a reason for the audit log, and timed-out members show a small clock. **Bans** in the server menu lists and unbans people.

Hovering a server in the bar shows a card with its owner, when it was created, how many members and how many online (when the app knows), the day you joined and its boost level. **Hide Muted Channels** in the server menu takes muted channels and categories out of the list, like the official client, except a channel with unread mentions, the open one and your call; it's saved per server on this computer. The member list starts with how many are online and how many members there are.

If a server asks you to accept its rules, the message box says so and opens them; servers with onboarding have **Server Onboarding…** and **Browse Channels…** in their menu. Browse Channels picks which channels and categories show in your list, or **Show All Channels**; with it off, only what you picked shows (the open channel and your call stay). Right-click a group DM → **Group Members…** to add friends or, as its owner, remove someone.

**Scheduled events**: when a server has events coming, **Events** at the top of the channel list shows how many and opens them: the cover, the time in your timezone and how long until it starts, where it is (a voice or stage channel, or somewhere else), how many are interested and **I'm Interested**. An event opens with its description, repetition and creator, and **Join** while it's live. With Create Events or Manage Events, **Create Event…** in the server menu (or in the list) creates one (place, name, description, start and end, cover image and simple repetitions), and an open event can be edited, started, ended, canceled or deleted. A live event puts the LIVE tag on its channel, and everything follows Discord live.

## Calls

Real voice with end-to-end encryption, in server voice channels and in DM and group calls. Clicking a voice channel opens the **call screen**, one tile per person in the theme's style. The **mixer** has a volume for each person, plus **Remove noise** and **Even out volume** per person, off by default. Voice channels show how long their call has been going. There's also a device picker, push-to-talk and filters, and a **soundboard** that plays your own sounds into the call. Other people's **cameras** show up on video in their tiles (click for focus or fullscreen), **Watch Stream** opens someone's Go Live stream in place of the grid, the camera button on the call bar sends **your own camera**, and **Share Your Screen** goes live with a screen or window, optionally with its sound; this needs FFmpeg, and only what's on screen is decoded. See [Voice calls](page:voice#cameras-and-streams).

**Stage channels** have their own icon and, while live, a red LIVE tag with the topic under the name. The call screen splits into Speakers and Audience, and the call bar has Request to Speak, Lower Hand, Accept or Decline an invite and Move to Audience; moderators start and end the stage and invite people to speak. The call bar also has **Discord's soundboard** (its default sounds and the server's, played for everyone in the call) and **emoji reactions** that float up over the person who sent them. A voice channel's **status** shows under its name and can be set from its menu or the call screen. See [Voice calls](page:voice).

**Talk time**: while you're in a call, the app counts how long each person talks, you included, from the green speaking ring. When you leave, a card shows "Call 47 min" and everyone sorted with bars, until you close it, join another call or two minutes go by; during the call, the bars button on the call bar shows the same, live. It stays in memory and is never sent anywhere (Settings → Voice → Talk time).

**Call history**: right-click a voice channel → **More** → **Call History** lists who joined and left, when and for how long, by day and by call, with whoever is in it now on top. It only has what the app saw while it was open, and says so: people who were already in the call when the app saw them are marked (the join time is approximate), and so are people who left while the app was disconnected and people still there when it closed (that's their leave time). One file per month in the settings folder, kept for 90 days and under 8 MB in total; Settings → Privacy → **Call history** turns it off and deletes it.

![The call screen](shot:f-call)

## The mascot

Terminal, the main mascot, plays an opening while the app connects (five to pick from), naps where a list is empty and, as the **corner mascot**, sits on the message box: it follows the mouse, reacts to what you write, can be grabbed and thrown, and does things on its own when you leave it alone. Settings → Mascot switches to the Classic mascot, sets how lively it is or turns the corner mascot off. See [The mascot](page:mascot).

![The corner mascot on the message box](shot:f-mascote)

## Network and languages

- **Proxy** for HTTP, HTTPS, SOCKS5 and SOCKS5h (Tor at `127.0.0.1:9050`), with separate fields for the address, port, login and password, for external media only or for everything except voice calls, which always connect directly. It's in Settings → Network and on the sign-in screen, which offers it when it can't reach Discord.
- **English and Portuguese** across the UI, network notices, demo data and theme options, and the whole interface in **Japanese** and **Russian**, including the built-in themes' descriptions and options. Discord timestamps, relative ones too ("3日前", "3 дня назад"), follow the language. Translations are one file per language (`i18n/ja.kdl`, `i18n/ru.kdl`), so a new language needs no code: a `.kdl` in the translations folder shows up in Settings → Language with how much it translates, and saving it updates the app on the spot. Texts with a count use each language's plural forms. It follows your system by default. [Translating larperCord](page:translating) has the steps and a translation editor that runs in the browser.
- **Text in any language**: Arabic letters are joined and right-to-left text comes in the right order, in messages and in the message box. A letter the theme's font lacks, in any script, comes from a system font that has it. Scripts that need shaping, like Devanagari or Thai, show their letters one by one.

## Make it yours

- [Themes](page:themes) rearrange the entire interface and reload on save. On Linux, themes with `palette "wal"` follow your wallpaper through pywal, and the `vidro` theme's transparent background is blurred by your compositor (Hyprland, KDE…). Windows has no blur, and it only reads pywal's colors when the `HOME` variable is set, without following the wallpaper live.
- [Plugins](page:plugins) in Lua add panels, right-click entries, notes under messages, commands and keybinds. Scam guard, CVE radar, GitHub cards, what did I miss, translate, reminders, highlights, clean links, and links and files come with the app.
- **Your own shortcuts**: the palette, search, settings, inbox, saved, themes, fullscreen, tabs, mute and deafen can take other keys in Settings → Keybinds. See [Changing a shortcut](page:shortcuts#changing-a-shortcut).
- **Optional vim navigation**: see [Shortcuts](page:shortcuts).
- **[The mascot](page:mascot)**: pick Terminal or Classic, its opening and how lively it is, or turn the corner mascot off.
