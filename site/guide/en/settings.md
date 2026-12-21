# Settings and files

Open settings with `Ctrl+,`. Changes apply right away and are saved in `settings.kdl`, in the larperCord folder: `~/.config/larpercord/` on Linux and `%APPDATA%\larpercord\` on Windows. There are 25 pages, in three groups: your user, the app, and larperCord itself.

## Searching settings

The field at the top of the menu searches every page at once: option names and their descriptions, section titles, the choices of a selector, the Features cards, themes, languages and plugins. Accents and capitals don't matter ("notificacao" finds "Notificações"), the English names work in any interface language, and every word you type has to match somewhere. Results are grouped by page, best first, with the matching part highlighted. Click one, or move with `↑` and `↓` and press `Enter`, and the page opens scrolled to the option, which pulses for a moment (with Reduce motion it just stays lit). `Ctrl+F` focuses the field while settings are open (it follows the key of **Search messages**, so changing that one changes both) and `Esc` clears it.

## The pages

| Page | What's there |
|---|---|
| **My Account** | Account details, your display name, pronouns and About me, avatar, banner and banner color, profile theme colors, display name style, the avatar decoration, profile effect and nameplate you own, with a live preview of your profile card; username, email and password; two-factor authentication (authenticator app, backup codes, SMS); requesting your data; disabling or deleting the account; and log out. See [Account security](page:account#account-security) |
| **Privacy** | Typing indicator, Tenor and Giphy animation, streamer mode, message log, keep messages on disk, clear cache, Rich Presence, the local Spotify, the game you're running (your list and Discord's), the warning before joining a server, text inside images (with Tesseract installed), and a button to the Network page |
| **Privacy & Safety** | The privacy kept in your Discord account: the spam filter for DMs, sensitive media, DMs from server members, message requests, who can send friend requests and showing your activity |
| **Authorized Apps** | Apps and sites you signed in to with Discord, what each can see, and **Deauthorize** |
| **Devices** | Where your account is signed in, with **Log Out** for each and for all the others |
| **Connections** | Linked accounts (Steam, GitHub, Spotify…) with their visibility, **Remove** and connecting a new one in the browser |
| **Alerts & Filters** | Alert words, word filter, ignored people (on your account or this computer) and focus mode |
| **Appearance** | Mode (dark, light, follow the system), theme with thumbnails and its options, text size, interface size (75 to 200%), compact mode, avatars, 24-hour clock, status ring, accent color, corners, custom theme colors, member list, status bar, the counters in the server bar, platform icons, resetting panel sizes, and the call timer on voice channels with its format |
| **Mascot** | Terminal or Classic, with a live preview, the opening (Terminal has five, or Shuffle) and **Replay the opening**, the corner mascot, how lively it is, its switches and the little plant. See [The mascot](page:mascot) |
| **Accessibility** | Reduce motion, role colors, underline links |
| **Animations** | A live preview, the **Animations** switch (the same option as Reduce motion, the other way around), following the system, speed, style and a switch for each group (below) |
| **Chat** | Autoplay GIFs, images from links, searching images on the web (and the site), data saver, video, looking inside .zip files, always show spoilers, Nitro emoji and stickers as images, markdown preview, the formatting bar, splitting long messages, the mention button, self-destructing messages, what changed in edits, open at the first unread, typing in the channel list, the last message in profiles. **Choose FFmpeg folder…** points the app at a "shared" FFmpeg 7, 8 or 9 you already have. Without FFmpeg, the video section says why it wasn't found, which package to install on Linux, and has a **Download FFmpeg** button on Windows |
| **Voice** | Microphone and output, volumes, voice activity or push-to-talk, microphone test, filters, noise suppression, talk time, a sound for each call event, the soundboard, video (other people's cameras, hardware decoding, stream volume) and your camera (which one, resolution, frame rate, hardware encoding, preview). See [Voice calls](page:voice) |
| **Notifications** | Desktop notifications (with the sender's photo and the message text, or not), in-app notices, taskbar flashing, the new message sound, going idle on your own (off, or after 5, 10, 15 or 30 minutes), the sound packs (Soft, Classic, 8-bit) with Export and Import, the [triggers](page:features#triggers), and the people who always notify or whose calls don't ring |
| **Keybinds** | Vim navigation and the shortcut list. Click a changeable shortcut and press the new keys; **Default** puts it back. See [Changing a shortcut](page:shortcuts#changing-a-shortcut) |
| **Language** | Follow the system, Português (Brasil), English (US), 日本語 (Japanese), Русский (Russian), or any language from a file in the translations folder, each with how much of the app it translates. Buttons open the translations folder and the [translation editor](translate:new) |
| **Network** | The proxy (type, address, port, login and password) and **Use the proxy for everything**. The sign-in screen has the same form under **Connect through a proxy**. See [Proxy](page:privacy#proxy) |
| **Advanced** | Developer mode (message IDs, "Copy ID"), reload themes on save, close to tray, opening when the computer starts (also minimized to the tray), text weight, the debug log, and how often Discord asked for a captcha or verification |
| **Features** | Every optional feature in one place, with a search box, in cards grouped by area: each card's switch is the same option as on its page, **Adjust…** opens that page at the option, and the ones added in this version say **New** |
| **Performance** | Live RAM, CPU per frame, frames skipped because nothing changed, idle CPU and messages per channel; where the memory goes; memory limits for images, each GIF and messages; and the **Renderer** (below) |
| **Code diagnostics** | A language server that checks the code block you're typing, off by default. See [Code diagnostics](page:lsp) |
| **Plugins** | A card for each plugin (what it is and what it asks for), on/off, errors, host approvals, its panel, Reload and Install bundled plugins |
| **Updates** | The current version, **Check for updates**, **Check when opening**, **Download and install** when there's a new version, and **Restart larperCord** |
| **What's new** | The changes in each version, **Take the app tour** and, when this version has its own, the What's new card again |
| **About** | Version and what it's built with. Click the mascot and it reacts |

**Animations** starts with a strip that loops three samples (a message arriving, a switch, a panel opening) with what's picked right now; it only moves while the page is on screen. **Follow the system** stops animations when GNOME has "Animations" off (read through the settings portal), KDE has the animation speed at its minimum (`AnimationDurationFactor=0` in `kdeglobals`) or Windows has "Show animations in Windows" off; it checks again when the window gets focus back. **Speed** (0.5× to 2×) multiplies the theme's `motion-speed`, and **Style** (Follow theme, Smooth, Spring, None) overrides the theme's `motion-style` when it isn't Follow theme. The groups are Conversation, Navigation and panels, Popups and menus, Voice and calls, Hover details, Decorations and Background; turning one off makes just those appear and disappear at once. The same switch is a card in Settings → Features.

**Renderer**, in Settings → Performance, is **Automatic** or one of the render backends SDL has on your computer (Vulkan, OpenGL, Direct3D…). It's read before the window opens, so it applies the next time the app starts. If the chosen one doesn't open, the app starts with the automatic one and the page says so. It's handy when one of them misbehaves with your graphics driver. The `LARPER_RENDERER` variable wins over this choice ([Environment variables](page:shortcuts#environment-variables)).

**Close to tray** is on by default: the larperCord icon stays in the system tray from launch until you quit, with **Open larperCord** and **Quit** in its menu even while the window is open, and closing the window keeps the app connected there. Left-clicking the icon brings the window to the front, or hides it to the tray if it's already open in front, and right-clicking opens the menu. Turned off, there's no icon at all and closing the window quits. Windows always has a tray. On Linux it needs a panel with a StatusNotifier tray: without one the switch is greyed out with the reason and closing the window quits. On Linux the icon lives in a small separate process (about 6 MB, with no wake-ups while idle), which comes back on its own if it dies.

**Open larperCord when the computer starts**, under **System** in the same page, is off by default. On Linux it writes `dev.larpercord.desktop` to `~/.config/autostart/` (or `$XDG_CONFIG_HOME/autostart/`), which your desktop opens at login, pointing at the larperCord you're running; turning it off deletes the file. On Windows it's the `larperCord` value in `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, which Task Manager's Startup apps also shows and can turn off. The switch shows what is really there, so turning it off in your desktop's or Windows' settings shows here too. **Start minimized to the tray** adds `--hidden`: the app opens with only the tray icon, already connected. It needs **Close to tray** and a tray: when there's none at login (it waits up to 15 s for the panel), or the account needs signing in, the window shows. The same option is a card in Settings → Features. Uninstalling with the scripts removes the entry.

**Open discord:// links with larperCord**, below it, makes larperCord the app for `discord://` links, the ones the browser's "Open in app" and other programs use. Nothing changes until you click it. On Linux it makes sure an app entry that takes links exists (the one from `install.sh` or the AUR package has `MimeType=x-scheme-handler/discord` and `%u`; with an older one, or none, it writes `~/.local/share/applications/dev.larpercord.desktop` pointing at the copy you're running) and runs `xdg-mime default dev.larpercord.desktop x-scheme-handler/discord`, or writes that line to `~/.config/mimeapps.list` itself when there's no `xdg-mime`. On Windows it writes `HKCU\Software\Classes\discord` with this `larpercord.exe`; `install.ps1` already does that when no other app (like Discord) has the links. The note under the button says who opens them now. When a link arrives and larperCord is already open, even only in the tray, it goes to that window instead of a second copy. Channel and message links open the channel at the message (`discord://-/channels/…`, also threads), invites open the join card (joining is still your click), user links open the profile, and Discord pages the app doesn't have (the store, account settings, discovery) open in the browser; login and authorization links are ignored.

**Save debug log** writes `debug.log` in the cache folder (`~/.cache/larpercord/` on Linux, `%LOCALAPPDATA%\larpercord\` on Windows) until you turn it off or close the app. **Open the log folder** and **Copy the file path** take you to it. The token never goes in the file. On Windows this is how you see the app's log, since the Windows build has no console.

**Delete all data…**, at the end of the same page, deletes everything larperCord keeps on this computer without uninstalling it: the settings and cache folders (settings, your themes, mascots, sounds and plugins, drafts, saved messages, the message cache, the downloaded FFmpeg and the logs) and the saved accounts with their tokens in the keyring or Credential Manager. It asks first, and **Cancel** is right there; after you confirm, the app closes and nothing gets written back on the way out. Your Discord account isn't touched.

## Privacy choices worth knowing

| Option | Default | Effect |
|---|---|---|
| Send typing indicator | on | Others see "typing…" while you write |
| Last message in profiles | on | Opening someone's profile in a server asks Discord's search for their latest message there, once per person and server |
| Animate Tenor and Giphy GIFs | off | Downloads from their site, which sees your IP. When off, you get a still preview through Discord |
| Streamer mode | off | Hides your email and username in settings |
| Message log | off | Deleted messages stay visible, marked, and edits keep the original. Local only |
| Keep messages on disk | on | Chats open instantly and `Ctrl+F` works offline. Only your user can read the files |

## Files on disk

Everything lives in two folders:

| | Linux | Windows |
|---|---|---|
| Settings and your files | `~/.config/larpercord/` | `%APPDATA%\larpercord\` |
| Cache and log | `~/.cache/larpercord/` | `%LOCALAPPDATA%\larpercord\` |

`XDG_CONFIG_HOME` and `XDG_CACHE_HOME` replace the first part when they're set, on either system. On Windows, type `%APPDATA%\larpercord` in File Explorer's address bar (or in `Win+R`) to open the folder. Settings → Plugins shows the full path of the plugins folder.

In the settings folder:

| File | What it is |
|---|---|
| `settings.kdl` | Settings, including per-theme options and colors, the shortcuts you changed (`keybind` lines), the renderer, each person's call volume, Mute for Me, Remove noise and Even out volume (by user ID), the DMs you pinned to the top and the servers that hide muted channels, and the soundboard's sounds (`soundboard-sound` lines) |
| `themes/*.kdl` | Your themes. Create the folder before opening the app, or restart it once (Settings → Updates → Restart larperCord) |
| `plugins/*.lua` | Your plugins |
| `plugins.kdl` | Which plugins are off, the hosts you approved, and the side panel |
| `plugin-data/` | What each plugin stores, per account |
| `drafts.kdl` | Unsent drafts per channel |
| `saved-<account>.json` | Saved messages and notes |
| `historico/<account>/` | Name history (`perfis.lph`), call history (`calls-YYYY-MM.lch`, one per month) and last seen (`visto.lpv`), only what the app saw; Settings → Privacy turns them off and deletes them |
| `accounts` | Saved accounts: ID, name and avatar only |
| `tokens/<ID>` | Remembered tokens, only when there's no keyring (Linux) or Credential Manager fails (Windows) |
| `sons/` | Copies of the sound files you picked in Settings → Voice |
| `mesa/` | Copies of the soundboard's sound files |
| `instance.lock`, `instance.port` | Keep a second copy of the app from opening; it brings up the first one instead |

In the cache folder:

| File | What it is |
|---|---|
| `messages/` | Message cache: 200 messages per channel, 50 MB cap |
| `debug.log` | Written only while Settings → Advanced → Save debug log is on. Starts over past 4 MB |
| `lsp-scratch/` | Folder the [code diagnostics](page:lsp) server runs in; emptied before each start |
| `ffmpeg/` | Windows only: what Settings → Chat → Download FFmpeg installs |

On Linux, the app's folders are `700` and the files with your data are `600`, so only your user can read them. On Windows they're inside your user profile, which other users can't open.

Two more, which stay under your home folder even with `XDG_CONFIG_HOME` or `XDG_CACHE_HOME` set:

| Path | What it is |
|---|---|
| `~/.config/larpercord/token` | Linux only: optional token file (`chmod 600`), from before multiple accounts |
| `~/.cache/wal/colors` | Read only: pywal's palette, for themes that use it. On Windows it's read only when `HOME` is set (`%HOME%\.cache\wal\colors`), and changes aren't followed |

On Linux, picking the Classic mascot writes the app menu icon to `~/.local/share/icons/hicolor/128x128/apps/larpercord.png` (under `XDG_DATA_HOME` when it's set), and going back to Terminal puts Terminal there, so the launcher and Wayland taskbars show the mascot you chose.

To go back to defaults, quit the app and delete `settings.kdl` from the settings folder (`~/.config/larpercord/` on Linux, `%APPDATA%\larpercord\` on Windows). Closing the window isn't enough while the app stays in the tray: use **Quit** in the tray icon's menu. To remove the app and everything it saved, see [Uninstall](page:getting-started#uninstall).
