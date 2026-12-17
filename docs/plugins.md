# Lua plugins

**English** · [Português](plugins.pt-BR.md)

Plugins are small scripts that add features to the app with no recompiling: panels, right-click
entries, commands, reminders, notes under messages. Every `.lua` file in your plugins folder is a
plugin:

| System | Folder |
|---|---|
| Linux | `~/.config/larpercord/plugins/` (`$XDG_CONFIG_HOME/larpercord/plugins` if set) |
| Windows | `%APPDATA%\larpercord\plugins\` (paste it in File Explorer's address bar to open it) |

The top of **Settings → Plugins** (`Ctrl+,`) shows the exact folder, and **Install bundled plugins**
creates it if it isn't there yet. On that page you can see what each plugin is, what it asks for and
any error it hit, turn it on or off (the choice is kept in `plugins.kdl`, next to the `plugins`
folder), approve the hosts it wants to talk to, let it [delete without asking](#actions), see its last
network requests, open its panel and **Reload** after editing a file.

**Turn all off** turns off every plugin that is on at once, which helps to find out whether one of
them causes a problem, and **Turn N plugins back on** brings back exactly those, even after the app
was closed. A plugin you turn on by hand in between leaves that set.

## The plugins that come with the app

**Settings → Plugins → Install bundled plugins** copies the missing ones to your folder. It never
overwrites a file you've edited and never removes anything.

| Plugin | What it does |
|---|---|
| [`translate.lua`](plugins/translate.lua) | Right-click a message, or the 🌐 on its toolbar, to see the translation under it. "Translate to…" picks another language for one message, its card sets the default target and source, and `/tr es hello` puts a translation in the message box. Off until you approve the host: see [HTTP](#larperhttp) |
| [`reminders.lua`](plugins/reminders.lua) | `/remind 10m call back`, `/remind tomorrow 9am pay the bill`, `/remind every day 8:30 standup`, or "Remind me" on a message. Notifies you at the right time, also after a restart. What already fired can come back in 10 minutes |
| [`highlights.lua`](plugins/highlights.lua) | Words to watch across all channels: a notification, a number on the panel for what you haven't seen, and a history that takes you to the message. You can mute a channel |
| [`scamguard.lua`](plugins/scamguard.lua) | Marks in red the classic Discord scams in other people's messages: addresses that imitate Discord or Steam (swapped letters, another alphabet, a disguised subdomain), fake free Nitro and gifts with a link, shortened links with bait, links that show one address and open another. Official addresses and talk with no link are never marked. "Not a scam" on a message keeps that address on a list for your account. `/scam` opens the panel with the latest ones. No network |
| [`cve.lua`](plugins/cve.lua) | Finds `CVE-2021-44228` and the like in messages and shows the severity, the CVSS score and a short summary under them, from the official CVE record. `/cve CVE-2021-44228` looks one up by hand, and the panel lists what was seen, worst first. Only the number goes out, once you approve the host; each answer is kept for days |
| [`github.lua`](plugins/github.lua) | `owner/repo#123` and links to GitHub issues, pull requests and repositories get a note with the title, the state and the stars. Public repositories only, with no login: GitHub allows few requests per hour without one, so answers are kept for a while and at the limit the notes just wait. Off until you approve the host |
| [`catchup.lua`](plugins/catchup.lua) | `/missed` or the panel sums up the unread messages in the open channel, or the last ones: how many from each person, mentions of you, questions left unanswered, links and files, each with a click to the message. It only looks when you ask |
| [`cleanlinks.lua`](plugins/cleanlinks.lua) | Removes tracking from the links you send (`utm_*`, `fbclid`, YouTube's and Spotify's `si`…). The app applies the rules when you send: the plugin doesn't see what you write |
| [`links.lua`](plugins/links.lua) | Every link and file in the messages loaded in the open channel: search, open, copy, go to the message. It only looks while its panel is open and keeps nothing on disk |
| [`currency.lua`](plugins/currency.lua) | `/dolar`, `/euro`, `/btc` and `/cotacao GBP`: the rate in reais, sent right away when it's fresh, otherwise put in the message box. The panel lists the rates and alerts like `USD < 5`, which notify you once when crossed. From economia.awesomeapi.com.br, once you approve the host |
| [`moneyconvert.lua`](plugins/moneyconvert.lua) | `US$ 20`, `€ 15`, `10 libras` and the like in a message get a note with the value in your currency (BRL, USD or EUR on its card). Only the exchange rates go out, from economia.awesomeapi.com.br |
| [`weather.lua`](plugins/weather.lua) | `/clima Recife` puts the weather in the message box: now, the day's high and low and when it rains. The panel saves a city and shows the week. From Open-Meteo, no key |
| [`brasil.lua`](plugins/brasil.lua) | `/cep`, `/feriados`, `/ddd` and `/cnpj` put the address, the year's holidays, the state of an area code or a company's details in the message box, checking the number first. From BrasilAPI |
| [`wiki.lua`](plugins/wiki.lua) | `/wiki term` puts the Wikipedia summary and the link in the message box, in the interface's language, with a search when the page doesn't exist and the options of a disambiguation page |
| [`dictionary.lua`](plugins/dictionary.lua) | `/significado palavra` (Dicionário Aberto) and `/define word` (dictionaryapi.dev) put up to three meanings in the message box, with similar words when it finds none |
| [`pokemon.lua`](plugins/pokemon.lua) | `/pokemon pikachu` or `/pokemon 25` puts a short card in the message box: number, types, size and base stats. From PokeAPI |
| [`steamprice.lua`](plugins/steamprice.lua) | Links to the Steam store get a note with the price (in reais by default), the discount and the reviews. Each game is looked up once an hour, at most three per message |
| [`steamfriends.lua`](plugins/steamfriends.lua) | A panel with who's online on Steam and in which game, for the profiles you add (public ones). Needs your Steam Web API key, which stays in the system keyring; a notice when a friend starts a game is optional |
| [`freegames.lua`](plugins/freegames.lua) | Free games on Epic, Steam and GOG: a notice when new ones show up, and a panel with Open and Tell the channel. From GamerPower, checked every 6 hours |
| [`anime.lua`](plugins/anime.lua) | `/anime name` follows a show on AniList, and the panel counts down to the next episode of each one, with a notice when it airs |
| [`lastfm.lua`](plugins/lastfm.lua) | `/np` sends what you're listening to on Last.fm, and the panel shows the song with its lyrics (from lrclib.net), refreshing only while open. Needs your Last.fm user and API key, kept in the system keyring |
| [`feeds.lua`](plugins/feeds.lua) | RSS and Atom feeds in a panel (YouTube channels, Hacker News, GitHub releases, news), with a notice for new items and Open and Share in the channel. The sites are the ones in its `@hosts`: edit it to add yours |
| [`dice.lua`](plugins/dice.lua) | `/rolar 2d20+3` (also `4d6k3`, `d%`, `dF`), `/sortear a b c` and `/moeda` send the result to the channel, with each die shown. `/roll`, `/pick` and `/coin` too. No network |
| [`quote.lua`](plugins/quote.lua) | Q + click on a message, or "Quote" on its menu, puts it in the message box as a quote, ready for your answer under it |
| [`sed.lua`](plugins/sed.lua) | `/s wrong/right` fixes your last message in the open channel, IRC style (`/s a/b/g` for every occurrence, `/s a b` for two words) |
| [`hide.lua`](plugins/hide.lua) | "Hide or show messages" on someone's menu collapses everything they write, only on your screen. `/escondidos` lists who's hidden, with Show |
| [`channelstats.lua`](plugins/channelstats.lua) | `/raiox` or its panel: who talks most, at which hours and weekday, how many messages have links or files, and the average length, over the messages loaded in the channel (up to 500) |
| [`status.lua`](plugins/status.lua) | GitHub, Cloudflare, npm, Reddit, Twitch, DigitalOcean, Vercel and Epic Games on a panel, checked every 5 minutes, with a notice when one gets worse and when it recovers. One switch per service on its card |
| [`uptime.lua`](plugins/uptime.lua) | Checks your sites every minute and notifies you when one goes down and when it's back. It comes with `example.com`: put your own sites in its `@hosts` line, then add the addresses on the panel |

None of them keeps the text of a message after it's deleted or edited: the plugin hears about it and
drops the old text. Highlights never writes other people's text to disk.

**New version of a bundled plugin:** when the app brings a newer `@version` of a file you have, its
card shows **Update to vX**. It only changes on that click, and your file stays next to it as
`name.lua.bak` (then `.bak2`, and so on): nothing is overwritten.

**No longer bundled:** bookmarks and the word filter became the app's own Saved messages and Alerts
and filters; snippets, timestamps, stats and some demos (calc, shrug, the old dado.lua…) left. If you have them
they keep working, and **Archive to antigos/** moves them to `plugins/antigos/`, which isn't loaded.
Nothing is deleted. The app still shows `<t:…>` times as dates, with or without a plugin.

## How plugins run

Plugin code runs on a thread of its own, never on the interface thread, so a slow or stuck plugin
can't make the app stutter. The interface and that thread only talk through two queues.

- Each plugin has its own Lua 5.4 state: one can't see another.
- **With no plugin on, the thread doesn't exist** and no Lua state is created. With plugins on and
  nothing happening, the thread is asleep: no polling, no timers, no frames. A plugin with a pending
  timer wakes it when that's due (and once a minute if the timer is far away, because a computer can
  sleep in the meantime).
- Plugins start when you're logged in, and start again when you switch accounts: each account has
  its own data.
- Everything a plugin sends to the screen is data (a tree, a rule, a note, a list of suggestions).
  The app draws and applies it on its own, without calling Lua per message, per frame or per key.
- There's no event for presence, typing or voice: they fire so often that listening to them would be
  a steady cost even with the plugin doing nothing.
- If the queue falls behind, a plugin that takes too long on each message loses messages instead of
  holding up the others. Its card says how many.

## An example

To start from a template instead, the [plugin starter](https://rshacudevidro.github.io/larperCord/guide/plugin-starter.html)
on the site builds a file with the parts you pick, and the [plugin directory](https://rshacudevidro.github.io/larperCord/guide/plugin-directory.html)
lists what each bundled plugin asks for.

```lua
-- @name Shrug
-- @name:pt Dar de ombros
-- @description /shrug sends a shrug.
-- @description:pt /shrug manda um dar de ombros.
-- @version 1.0.0
-- @capabilities send

larper.command("/shrug", function(args)
  local text = "¯\\_(ツ)_/¯"
  if args ~= "" then text = args .. " " .. text end
  larper.send(larper.channel(), text)
end)
```

Type `/shrug no idea` in the message box and the channel receives `no idea ¯\_(ツ)_/¯`. The
`/shrug` itself never goes to Discord.

## The manifest

The comments at the top of the file say what the plugin is. The app reads them without running
anything, so the settings page shows them even for a plugin that's off.

| Line | What it's for |
|---|---|
| `-- @name Bookmarks` | The name |
| `-- @name:pt Favoritos` | The name in another language: any code, like `pt`, `ja`, `ru` or `pt-BR` (up to 12) |
| `-- @description …` | One or two sentences (and `-- @description:<code> …` per language) |
| `-- @version 1.0.0` | Shown next to the name |
| `-- @capabilities menu, panel, storage` | What it asks for. Shown on its card, and the only things it can use |
| `-- @hosts api.example.com, *.cdn.example.com` | The hosts for [`larper.http`](#larperhttp): a name, or `*.` and a domain for its subdomains. Up to 8 |
| `-- @credentials api.example.com` | The hosts in `@hosts` that may receive `Authorization` or `X-API-Key`. The card warns about them |

The card shows the name and description in the interface's language: the exact code, then the base
language (`pt-BR` for `pt`), then English, then the line with no code. A Japanese or Russian
interface with no `:ja` or `:ru` line shows English, never Portuguese.

| Capability | Gives access to |
|---|---|
| `messages` | `larper.on("message")`, `larper.on("edit")`, `larper.on("delete")`, `larper.on("click")`, `larper.messages` |
| `send` | `larper.send` |
| `notify` | `larper.notify` |
| `storage` | `larper.storage` |
| `timers` | `larper.after`, `larper.every` |
| `panel` | `larper.panel` |
| `menu` | `larper.menu` |
| `decorate` | `larper.decorate`, `larper.undecorate`, `larper.rules`, `larper.on("dismiss")` |
| `composer` | `larper.insert` |
| `http` | `larper.http` (needs `@hosts`), `larper.on("hosts")` |
| `lsp` | `larper.lsp` |
| `settings` | `larper.settings` |
| `completions` | `larper.completions` |
| `rewrite` | `larper.rewrite` (its card says "Changes what you send") |
| `links` | `larper.open` (its card says "Opens links") |
| `secrets` | `larper.secrets` (its card says "Keeps secrets") |
| `actions` | `larper.react`, `larper.edit`, `larper.delete`, `larper.pin`, `larper.unpin`, `larper.thread` (its card says "Acts on messages") |
| `localnet` | With `http`: an approved host may answer from an address on this computer or the local network (its card says "Local network") |

`send` also covers `larper.reply`, `composer` also covers `larper.attach`, and `http` covers every
method (`get`, `post`, `put`, `patch`, `delete`, `head`, `request`). Commands, keybinds,
`larper.channel`, `larper.guild`, `larper.jump`, `larper.copy`, `larper.lang`, `larper.tr` and
`larper.json` don't need any capability. Calling something the manifest doesn't ask for raises an error that says
what to add.

**Files with no manifest** keep working: they are "old API" plugins, with `messages`, `send`,
`notify` and `lsp`. To use anything newer, add a manifest. A manifest with a mistake (an unknown
capability, a bad host) stops the plugin from starting, and the card says why. A plugin that reads
messages and can also send something out (`messages` with `http` or `links`) gets a warning line on
its card, on top of the labels.

## Limits

These are what make it safe to run other people's scripts next to your account.

- **A plugin never sees your token or your email.**
- **Sending a message only works directly from a gesture on that plugin**: its command, keybind,
  panel button (or Enter in one of its inputs), menu entry or a [click on a message](#clicks-on-messages)
  it listens for (with a key held, or the middle button). Not at load time, in another event, in a
  timer or in the answer to an HTTP request. Replying on its own would turn the account into a
  *self-bot*, which Discord forbids and usually punishes with a ban. There are no auto-replies,
  auto-reactions or anything else that writes to the account in the background.
- `larper.insert`, `larper.jump`, `larper.copy`, `larper.open` and `larper.panel.open` also need a
  gesture: a background plugin can't type into your message box or move you around. The one
  exception: the answer to an HTTP request made in a gesture can call `larper.insert`. It still can't
  send.
- The [actions](#actions) (`larper.reply`, `larper.react`, `larper.edit`, `larper.delete`,
  `larper.pin`, `larper.unpin`, `larper.thread`, `larper.attach`) need the gesture itself too, never
  another event, a timer or an HTTP answer, and have a ceiling per gesture and per minute. Attaching
  a file always asks you first, on screen, and so does deleting, unless you turn on
  [Delete without asking](#actions) on that plugin's card.
- **No files, programs or raw sockets.** Only `string`, `table`, `math`, `utf8` and the basic
  functions, plus `os.time`, `os.date`, `os.clock` and `os.difftime`. There is no `io`,
  `os.execute`/`os.remove`/`os.getenv`, `require`, `package`, `debug`, `coroutine`, `load`,
  `loadfile`, `dofile`, `collectgarbage` or `string.dump`.
- **Instructions**: each call (loading the file, an event, a command…) can run up to ~5 million
  instructions. Go past that and the plugin is **stopped**, with the error on its card. `pcall` can't
  catch this error.
- **Memory**: up to 8 MB per plugin; going over is a regular `not enough memory` error.
- **Errors** don't bring the app down: they become a red notice and are written on the plugin's card,
  with `file:line`. An error while loading the file, or 10 errors later on, stops the plugin. Fix the
  file and click **Reload** (or turn it off and on).
- Files over 256 KB aren't loaded; at most 64 plugins. If events arrive faster than a plugin handles
  them, the excess messages are dropped; what you do on it never is.

Plugins run with your account: only use files you've read and understand.

## API

Everything lives in the global table `larper`. Discord IDs are strings (`"1234567890"`).

### `larper.on(event, function)`

| event | when | argument |
|---|---|---|
| `"message"` | a new message arrives in any channel (including your own) | `msg` |
| `"edit"` | someone edited a message | `msg`, with the new text |
| `"delete"` | a message was deleted | `{ id, channel }` (IDs) |
| `"dismiss"` | you closed this plugin's note with its × | `{ id }` |
| `"ready"` | the app connected (or the plugin started while the app was already connected) | none |
| `"channel"` | you opened another channel | `{ id, name }`, or `nil` |
| `"lang"` | the app's language changed: draw your panel again | none |
| `"panel"` | your panel opened or closed on the screen | `true` or `false` |
| `"hosts"` | you approved or removed a host on the plugin's card | none |
| `"click"` | you clicked a message with a key held, or with the middle button: see [Clicks on messages](#clicks-on-messages) | `msg`, `info` |

`msg` has:

| field | example |
|---|---|
| `msg.content` | `"good morning"` |
| `msg.author` | `{ id = "1001", name = "ana" }` |
| `msg.channel` | `{ id = "5000", name = "general" }` |
| `msg.guild` | `{ id = "500", name = "Server" }`, or `nil` in direct messages |
| `msg.mine` | `true` if you sent it |
| `msg.ignored` | `true` if you ignore whoever wrote it |
| `msg.id` | `"1350000000000000000"` |
| `msg.time` | seconds since 1970 |
| `msg.attachments` | how many |
| `msg.files` | only from `larper.messages({ files = true })`: a list of `{ name, url, size }` |
| `msg.reply_to` | the ID of the message it replies to, if any |
| `msg.mentions_me` | only from `larper.messages`: `true` if it calls you (a mention, one of your roles, `@everyone`) |

`"message"` and `"edit"` take a third argument, `{ contains = { "cve-", "://" } }` (up to 16 pieces of
text of up to 64 bytes each, ignoring case): your function only runs for messages with one of them, and the others don't even
reach Lua. Use it whenever you can, so a plugin that cares about few messages costs nothing on the rest.

The history loaded when you open a channel doesn't fire `"message"`, only what arrives live.
System messages (someone joined, pinned…) don't either. A plugin never gets what was deleted, or a
message's text from before it was edited, not even with the message log turned on.

```lua
larper.on("message", function(msg)
  if not msg.mine and msg.content:lower():find("pizza", 1, true) then
    larper.notify(msg.author.name .. " talked about pizza in #" .. msg.channel.name)
  end
end)
```

### Clicks on messages

`larper.on("click", function(msg, info) … end)` runs when you click a message in the conversation
with a key held (`Ctrl`, `Shift`, `Alt`, `Super` or any other, like `Backspace`) or with the middle
button. It needs `messages`, like the other events that bring a `msg`. `info` has:

| field | example |
|---|---|
| `info.button` | `"left"`, `"right"` or `"middle"` |
| `info.ctrl`, `info.shift`, `info.alt`, `info.super` | `true` or `false` |
| `info.keys` | the other keys held, with the names `larper.keybind` uses, as `true`: `info.keys.backspace`, `info.keys.e`, `info.keys.f2`. Always a table, empty when there are none |

```lua
-- @name Backspace delete
-- @capabilities messages, actions
larper.on("click", function(msg, info)
  if info.button == "left" and info.keys.backspace then
    larper.delete(msg) -- asks on screen first, unless "Delete without asking" is on
  end
end)
```

- **The click is a gesture on that plugin**, like its keybind: `larper.delete`, `larper.react`,
  `larper.send` and the other [actions](#actions) work inside the function, with the same ceilings
  per gesture and per minute (one delete per click, 5 a minute). Each plugin that listens gets the
  click as a gesture of its own.
- **Without the question**: `larper.delete` asks you on screen each time. To make Backspace + click
  delete straight away, like the Vencord plugin, turn on [Delete without asking](#actions) on that
  plugin's card.
- **A plain left or right click doesn't fire it.** Those belong to the app (selecting text, opening
  the message menu) and happen all the time, so they can't count as asking a plugin for something,
  the same way `ctrl+c` can't be a keybind.
- **Only where nothing else takes the click.** A link, a mention, an image or video, a reaction, a
  button, the toolbar of the hovered message or a note's × keep their click, and it doesn't fire.
  Neither do clicks on deleted, still-sending or system messages, or in the floating window.
- **The app still does its part**: a left click still moves the text selection there, and a right
  click still opens the message menu. What the function returns is ignored: plugins run on their own
  thread and the app never waits for one, so the click has already been handled when the function
  runs. The middle button, or the left one with a key held, gets in the way least.
- With the message box focused, a held `Backspace` also erases in it: click the conversation once
  first.

### `larper.command("/name", function(args))`

A local command: when you send a message that starts with `/name`, the function runs with the
rest of the text (`args`, trimmed at both ends, `""` if there's nothing) and **nothing goes to
Discord**. The name is `/` followed by letters, numbers, `_` or `-` (up to 32). If two plugins
register the same name, the first one in file name order wins. A `/something` that no enabled
plugin knows is sent as normal text.

### `larper.keybind("ctrl+shift+x", function)`

A keyboard shortcut. Modifiers: `ctrl`, `shift`, `alt`, `super` (the Windows key on Windows; `win`,
`meta` and `cmd` mean the same). Windows and many Linux desktops use a lot of Super combinations
themselves, so pick `ctrl` or `alt` when you can. Keys: `a`–`z`, `0`–`9`,
`f1`–`f24`, `enter`, `space`, `tab`, `backspace`, `delete`, `insert`, `home`, `end`, `pageup`,
`pagedown`, `up`, `down`, `left`, `right`, `,` `.` `/` `;` `-` `=`. Every key except F1–F24 needs
`ctrl`, `alt` or `super` (otherwise it would fire while you type), and `ctrl` with `a`, `c`, `v`, `x`,
`y` or `z` alone is left to typing.
The shortcut works outside settings and the command palette, including with the text box focused.
The app's own shortcuts (`Ctrl+K`, `Ctrl+W`…) keep working alongside it: pick another combination.

### `larper.notify(text, [options])`

Shows a notice at the top of the window. With the window unfocused (and "Desktop notifications"
on), a system notification goes out too, except in focus mode. With `{ desktop = true }` the system
notification goes out even with the window focused or in focus mode, for something the person
explicitly asked for, like a reminder. At most 20 per 10 seconds and 6 system notifications a minute
per plugin (20 a minute across all of them); the rest are dropped silently.

### `larper.send(channel, text, [options])`

Sends a real message, as if you had typed it. `channel` can be `nil` (the open channel), a table
with an `id` (like `larper.channel()` or `msg.channel`) or the ID as a string.
`text` is 1 to 2000 bytes. With `{ reply_to = msg }` (a message or its ID) it goes as a reply to that
message, which must be in the same channel. At most 5 per gesture, counting `larper.reply`. See
[Limits](#limits).

### `larper.channel()` and `larper.guild()`

The open channel (`{ id, name }`) and its server (`{ id, name }`). `nil` when no channel is open
(friends screen) or, for `guild()`, in a direct message.

### `larper.messages([options], function(list))`

The messages loaded in the open channel, oldest first, as a copy. Options: `channel` (an ID), `limit`
(200 by default, up to 500) and `files` (`true` also brings `msg.files`, so only who asks pays for
it). `contains` works as in `larper.on`. The list also has `list.last_read`: the ID of the last message
already read before you opened this channel, when there are unread ones. The answer arrives in
`function`, later. It returns `false`, and never calls the function, if you ask again within half a second.

### `larper.jump(channel, message)`

Opens the channel and goes to the message, fetching it if needed. Needs a gesture.

### `larper.insert(text)`

Puts text in the message box. It never sends. Needs a gesture, or the answer to an HTTP request made
in one.

### `larper.copy(text)` and `larper.open(url)`

`larper.copy` puts text on the clipboard. `larper.open` opens an `http://` or `https://` address in the
browser, and needs the `links` capability: an address can carry data, so the card warns when the
plugin also reads messages. Both need a gesture.

### `larper.completions(trigger, list)`

Suggestions in the message box while someone types the trigger at the start of a word:

```lua
larper.completions(";", { { name = "hi", text = "Hello, how are you?", hint = "greeting" } })
```

Typing `;h` shows the list, and picking one puts `text` in the box, instead of `;h`. It never sends.
The list stays with the app, so the search runs on every key without calling your plugin; call this
again when it changes. The trigger is one of `;` `!` `$` `%` `&` `+` `=` `?` `^`. Up to 256 suggestions
and 256 KB per plugin.

### `larper.rewrite(list)`

Fixed rules for the text the person sends:

```lua
larper.rewrite({
  { strip_params = { "utm_*", "fbclid" } },                 -- in links, anywhere
  { strip_params = { "si" }, host = "youtu.be" },           -- only there and on its subdomains
  { replace_host = "old.example.com", with = "new.example.com" },
  { word = "btw", with = "by the way" },                    -- whole words, ignoring case; no mention or link
})
```

The app applies them when sending, after mentions are resolved. Your plugin doesn't see what was
written and nothing runs while typing. Code blocks, mentions and emoji stay as they are. If the result
wouldn't fit in a message, the text goes as written. Each call replaces the plugin's rules; up to 256,
counting each parameter. It doesn't touch what `larper.send` sends, or edits.

### `larper.lang()` and `larper.tr(…)`

`larper.lang()` is the interface's real language code: `"pt"`, `"en"`, `"ja"`, `"ru"` (and any
language the app gains later).

`larper.tr{ pt = "olá", en = "hello", ja = "こんにちは" }` is the text in the interface's language,
with any language codes as keys (`pt-BR`, `zh_Hant`…). It picks the exact code, then the base
language (`pt-BR` serves `pt`, and the other way around), then English, then the first one by code.
The old form `larper.tr("olá", "hello")` keeps working: Portuguese for a Portuguese interface,
English for every other language. Plugins should use it for all their text, and draw again on
`larper.on("lang", …)`.

The same table works wherever a plugin shows a label: `larper.menu` and its `choices`, the panel and
`larper.settings.set` (`title`, `text`, `label`, `hint`, `placeholder`, `subtitle`, `meta`, `empty`),
the `hint` of `larper.completions` and the `badge`, `note` and `label` of `larper.decorate` and
`larper.rules`. Menus are drawn in the current language on their own; for the rest, publish again on
`"lang"`.

### `larper.after(seconds, function)`, `larper.every(seconds, function)`, `larper.cancel(id)`

Timers that run while the plugin is on, and die with it. Both return an ID for `larper.cancel`.
`every` has a minimum of 1 second. A plugin can have up to 64. To survive a restart, keep the time in
`larper.storage` and start the timer again when the plugin loads, as `reminders.lua` does.

### `larper.storage`

Data that stays between restarts, separate for each plugin and account, on this computer
(`~/.config/larpercord/plugin-data/` on Linux, `%APPDATA%\larpercord\plugin-data\` on Windows). Up to
1 MB per plugin.

| Function | What it does |
|---|---|
| `larper.storage.get(key)` | The value, or `nil`. It's a copy: changing it doesn't save |
| `larper.storage.set(key, value)` | Saves a string, number, boolean or table (a list, or with string keys). `nil` deletes. Raises an error if it doesn't fit, leaving the old value there |
| `larper.storage.delete(key)` | Deletes |
| `larper.storage.keys()` | The list of keys |
| `larper.storage.clear()` | Deletes everything |

It goes to disk shortly after the change, off the interface thread, and when the plugin stops. A file
that can't be read is kept next to it as `.bad`, and the plugin starts empty with the error on its card.

### `larper.panel`

A panel the app draws in a side panel the person can dock on either side and resize. Reach it with the
button in the channel header, the command palette (`Panel: name`) or **Open panel** on the plugin's
card. You describe it as data; publish again whenever something changes.

```lua
local function draw()
  larper.panel.set({
    title = larper.tr("Meu painel", "My panel"),
    { type = "heading", text = "Heading" },
    { type = "text", text = "Text that wraps", style = "muted" },
    { type = "input", key = "search", placeholder = "Search", value = query,
      on_change = function(v) query = v; draw() end,
      on_submit = function(v) end },
    { type = "row",
      { type = "button", label = "Save", style = "accent", on_click = function() end },
      { type = "button", label = "Delete", style = "danger", on_click = function() end },
    },
    { type = "bar", label = "ana", value = 12, max = 30, text = "12" },
    { type = "select", key = "kind", label = "Show", value = kind,
      options = { { value = "all", label = "Everything" }, { value = "new", label = "New" } },
      on_change = function(v) kind = v; draw() end },
    { type = "toggle", key = "sound", label = "Sound", hint = "Optional text below", value = sound,
      on_change = function(on) sound = on end },
    { type = "separator" },
    { type = "list", empty = "Nothing here yet.", items = {
      { title = "Title", subtitle = "Up to 4 lines", meta = "12:30",
        on_click = function() end,
        actions = { { label = "Remove", style = "danger", on_click = function() end } } },
    } },
  })
end
```

| Type | Fields |
|---|---|
| `text` | `text`, `style` (`muted`, `accent`, `danger`) |
| `heading` | `text` |
| `separator` | none |
| `row` | buttons in its list part, wrapping when they don't fit |
| `button` | `label`, `style`, `on_click` |
| `input` | `key` (required), `placeholder`, `value`, `on_change(text)`, `on_submit(text)` (Enter), `clear` (empties on Enter) |
| `bar` | `label`, `value`, `max`, `text`, `style` |
| `select` | `key` (required), `label`, `value`, `options` (`{ value, label }`), `on_change(value)` |
| `toggle` | `key` (required), `label`, `hint`, `value`, `on_change(true or false)` |
| `list` | `items`, `empty` (the text when there are none) |
| list item | `title`, `subtitle`, `meta`, `on_click`, `actions` (buttons) |

Any of them takes a `key`. While someone is typing in an input, publishing doesn't overwrite what's
there; with the focus elsewhere, `value` wins. `larper.panel.open()` (needs a gesture) and
`larper.panel.close()` show and hide it. Up to 4000 items and 1 MB of text. A click on an option or a
toggle counts as a gesture. A `badge` next to `title` (a short text, like `"3"`) shows on the panel's
tab and as a dot on the channel header button, which then opens that panel first. Publish without it to
clear.

### `larper.settings.set(list)`

Options on the plugin's card in **Settings → Plugins**, with the same types as a panel, usually `select`
and `toggle`. They show while the plugin is on. Your plugin keeps the value, with `larper.storage`, and
publishes again on `"lang"`:

```lua
-- @capabilities settings, storage
local target = larper.storage.get("target") or "auto"
local function options()
  larper.settings.set({
    { type = "select", key = "target", label = larper.tr("Traduzir para", "Translate to"), value = target,
      options = { { value = "auto", label = "App language" }, { value = "es", label = "Spanish" } },
      on_change = function(v) target = v; larper.storage.set("target", v) end },
  })
end
larper.on("lang", options)
options()
```

### `larper.menu(where, label, function, [options])`

An entry on the right-click menu. `where` is `"message"` (the function receives `msg`, as in
`larper.on`, for the message you clicked) or `"user"` (it receives `{ id, name }`). `label` is a string
or a table of languages, like `{ pt = "…", en = "…", ja = "…" }`. Up to 4 per plugin. With "Menus with
submenus" on (Settings → Features, on by default), the plugins' entries go together in the Plugins ▸
submenu when the menu has more than one. Options:

| Option | What it does |
|---|---|
| `choices` | A second list, up to 16 `{ value, pt, en, ja, … }` (or `{ value, label = … }`). Clicking the entry opens it, and the `value` picked is the function's second argument |
| `toolbar` | An emoji: the entry also becomes a button on the toolbar of the hovered message, with the label as a tooltip. Only for `"message"`, and at most 3 across all plugins |

```lua
larper.menu("message", { pt = "Traduzir para…", en = "Translate to…" }, function(msg, lang)
  translate(msg, lang)
end, { choices = { { value = "es", pt = "Espanhol", en = "Spanish" } } })
```

### `larper.decorate(message, options)` and `larper.undecorate(message)`

Marks a message, only on your screen. `message` is an ID or a `msg`.

| Option | What it does |
|---|---|
| `badge` | A small label under the message |
| `note` | A line of text under the message, up to 2000 bytes, with an × to dismiss |
| `collapse` | `true` collapses it to one line, with "show" |
| `label` | The text of that line |
| `style` | `"danger"` shows it in red, for a warning |

Up to 4096 per plugin. When a message is deleted, what was on it goes too. When the person closes a
note with its ×, `larper.on("dismiss")` tells you.

### `larper.rules(list)`

The same thing as rules the app applies on its own, including to messages that arrive later, without
calling your plugin:

```lua
larper.rules({
  { word = "spoiler", collapse = true, label = "Collapsed by my filter" },
  { user = "1234567890", badge = "!" },
})
```

`word` matches whole words, ignoring case. Each call replaces the plugin's rules. Up to 256. Your own
messages are never affected.

### `larper.http`

Requests to the outside world, off the interface thread. This is the only network a plugin has.

```lua
-- @capabilities http
-- @hosts api.example.com
larper.http.get("https://api.example.com/x?q=" .. larper.urlencode(text), function(res)
  if res.ok then local data = larper.json.decode(res.body) end
end)
```

`larper.http.get(url, [options], function)`, `larper.http.post`, `larper.http.put`,
`larper.http.patch` and `larper.http.delete(url, [options], function)`, `larper.http.head(url,
[options], function)` (status and headers only) and `larper.http.request(url, { method = "PUT", … },
function)`. Options: `body` (up to 64 KB; not with `GET` or `HEAD`) and `headers`. The function
receives `{ ok, status, body, headers, error }`. `ok` is a 2xx status. `error` is `"not_approved"`,
`"rate_limited"`, `"too_big"`, `"redirect"`, `"local_network"` or `"network"`.

- **HTTPS only**, and only to a host in `@hosts` that **you approved on the plugin's card**, separately
  for each plugin and host. Until then nothing goes out, and the plugin gets `not_approved`.
  `larper.http.allowed(host)` says whether it's approved (it also takes a `*.example.com` item).
- `*.example.com` in `@hosts` covers the subdomains of `example.com` (not `example.com` itself: list
  both if you need both), and is approved once for all of them. A wildcard on a whole top-level domain
  (`*.com`), a public suffix (`*.co.uk`) or a shared hosting domain where each subdomain belongs to
  someone else (`*.github.io`, `*.vercel.app`, `*.netlify.app`, `*.pages.dev`, `*.herokuapp.com`,
  `*.web.app`, `*.azurewebsites.net`, `*.cloudfront.net`, `*.s3.amazonaws.com`…) stops the plugin
  from starting. `*.someone.github.io` is fine.
- A URL with a user, a port or characters that aren't encoded raises an error. So does a host that's
  not in `@hosts`. Discord's own domains can't be declared at all, not even through a wildcard or a
  redirect.
- **Not the local network.** If an approved name points to an address on this computer or your
  network (127.0.0.1, 10.x, 172.16–31.x, 192.168.x, 169.254.x, 100.64–127.x, `::1`, `fe80::`,
  `fc00::`/`fd00::`, or IPv6 carrying one of those), the connection isn't made and the plugin gets
  `local_network`. A plugin for a home server with a public name declares `localnet` next to `http`,
  and its card says so before you turn it on. Through a proxy (Settings → Network) the proxy resolves
  the name, so this check is the proxy's.
- **Redirects** are followed only to a host this plugin has approved, over HTTPS, up to 5 in a row.
  Anything else stops there with `error = "redirect"`. A 303 (and a 301 or 302 after a `POST`) becomes
  a `GET` without the body, as browsers do.
- **Headers you can send**: `Accept`, `Accept-Language`, `Content-Type`, `If-None-Match` and
  `If-Modified-Since`; anything else is dropped. `Authorization` and `X-API-Key` only go to a host in
  `@credentials` that you approved: for any other host they're an error. A redirect to a host that
  isn't in `@credentials` leaves them behind. The app sends no cookies, no token and no Discord
  headers, and the Inspector never shows these two values.
- **Headers you can read**, in `res.headers` with lowercase names: `content-type`, `content-length`,
  `content-language`, `etag`, `last-modified`, `cache-control`, `expires`, `age`, `date`,
  `retry-after`, `location`, `link`, `x-total-count`, `x-request-id` and the ones starting with
  `x-ratelimit-`, `x-rate-limit-` or `ratelimit-`. Never `set-cookie`.
- Limits: answers up to 1 MB, 20 seconds per request including the redirects, 3 at a time and 30 a
  minute per plugin.
- It respects your proxy, if you have one.

**Network log**: the plugin's card in Settings → Plugins lists its last 32 requests: the time, the
method, the host, the path without the query string, the status (or the error), the size and how long
it took. Never a header value or a body.

### `larper.secrets`

API keys and passwords, in the system keyring instead of `larper.storage`: the Credential Manager
on Windows, the Secret Service (`secret-tool`) on Linux. Each plugin only sees its own, and the app
never writes them to its log. Without a keyring on Linux they go to a file only you can read, like the
account token.

```lua
-- @capabilities secrets, http, settings
-- @hosts api.example.com
-- @credentials api.example.com
local key = larper.secrets.get("api_key")
larper.http.get("https://api.example.com/me", { headers = { Authorization = "Bearer " .. (key or "") } }, show)
```

| Function | What it does |
|---|---|
| `larper.secrets.get(key)` | The text, or `nil`. It asks the keyring every time: keep it in a variable |
| `larper.secrets.set(key, value)` | Saves 1 to 2048 bytes. `nil` deletes. An error if the keyring refuses |
| `larper.secrets.delete(key)` | Deletes |

The key is 1 to 64 letters, digits, `.`, `_` or `-`, and the plugin's file name can only use those
characters too.

### Actions

Changes to messages in your account, the same way the app's own buttons do them: with the same
permissions, the same send limits, and in the demo the same answers. All of them only work directly
from a [gesture](#limits) on that plugin, and the app checks again before acting: a message that no
longer exists, someone else's message to edit or a missing permission is refused, and the reason
shows up on the plugin's card. `message` is a `msg` or its ID.

| Function | Capability | Per gesture | Per minute | What it does |
|---|---|---|---|---|
| `larper.reply(message, text)` | `send` | 5, with `larper.send` | | Replies to the message, in its channel |
| `larper.react(message, emoji)` | `actions` | 5 | 30 | Adds a reaction: an emoji (`"👍"`) or a custom one (`"name:123"`). If it's already there, nothing changes |
| `larper.edit(message, text)` | `actions` | 3 | 20 | Changes the text of one of your own messages (1 to 2000 bytes) |
| `larper.delete(message)` | `actions` | 1 | 5 | Asks you on screen, showing the message, and deletes it if you confirm (straight away with **Delete without asking**, below). Someone else's only if you can manage messages there |
| `larper.pin(message)`, `larper.unpin(message)` | `actions` | 3 | 10 | Pins or unpins. Needs "Manage messages" in that channel |
| `larper.thread(message, name)` | `actions` | 1 | 5 | Starts a thread from the message (name of 1 to 100 bytes) |
| `larper.attach(channel)` | `composer` | 1 | 5 | Asks you on screen and opens the app's file picker. The file goes to that channel's message box and waits for you to send it: the plugin never learns which file it was |

Going over a ceiling, or calling one of these outside a gesture, raises an error in the plugin.

**Delete without asking**: the card of a plugin with `actions` in **Settings → Plugins** has this
switch, off until you turn it on, for that plugin alone, and kept in `plugins.kdl`. With it on, that
plugin's `larper.delete` deletes right away instead of asking. Nothing else changes: it still only
works straight from a gesture on the plugin (your click, keybind, command, button or menu), still one
per gesture and 5 a minute, and still only messages you could delete yourself. While it's on, the card
says so in red. `larper.attach` always asks.

### `larper.json.encode(value)`, `larper.json.decode(text)` and `larper.urlencode(text)`

`decode` returns the value, or `nil` and an error message. `encode` takes what `larper.storage.set`
takes.

### `larper.lsp(lang, argv)`

Proposes a language server for code blocks in the message box
([code diagnostics](lsp.md)): `lang` is the block tag or a language key from that page (`"zig"`,
`"python"`, `"haskell"`), and `argv` is the program and its arguments, with no shell involved.

```lua
larper.lsp("haskell", {"haskell-language-server-wrapper", "--lsp"})
```

This does not run anything. The proposal appears under Settings → Code diagnostics, off, with the
full command. It only runs after you turn it on, for that plugin, language and exact command;
changing the command turns it off again. The plugin never sees what you type or what the server
answers. A plugin can propose up to 8 servers; calling this again for the same language replaces
the proposal.

### `print(...)`

Goes to the app's log, not to the interface, as `[name.lua] …`. If you started the app from a
terminal, it shows up there. On Windows the app has no terminal: turn on **Settings → Advanced → Save
debug log** and click **Reload** in Settings → Plugins. The lines then go to
`%LOCALAPPDATA%\larpercord\debug.log` (`~/.cache/larpercord/debug.log` on Linux), and **Open the log
folder** takes you there. The log stays on until you turn it off or close the app.
