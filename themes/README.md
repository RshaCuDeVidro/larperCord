# Writing themes

**English** · [Português](README.pt-BR.md)

A larperCord theme is a [KDL](https://kdl.dev) file that describes **the whole interface**:
colors, fonts, styles and the layout tree. You can change the position of everything without writing
a line of code.

Put the file, for example `meu-tema.kdl`, in your themes folder:

| System | Folder |
|---|---|
| Linux | `~/.config/larpercord/themes/` (or `$XDG_CONFIG_HOME/larpercord/themes/` when that variable is set) |
| Windows | `%APPDATA%\larpercord\themes\`, usually `C:\Users\<you>\AppData\Roaming\larpercord\themes\`. To open it, paste `%APPDATA%\larpercord` in File Explorer's address bar |

You can also use `themes/` when running from inside the repository. The app watches the theme folders that
exist when it opens. If you just created the folder, restart larperCord once: Settings → Updates →
**Restart larperCord**. Closing the window doesn't count, because by default it only hides the app in the tray.
**From then on, saving the file reloads the app right away.** If there's an error, a notice shows
`file:line:column` and the previous theme stays in effect.

Save the file as UTF-8. On Windows, Notepad's "UTF-8" is right. Don't use "UTF-16" ("Unicode"), which is
also what `>` writes in Windows PowerShell 5.1: the theme won't load and you get a syntax error. "UTF-8 with
BOM" (what `Set-Content -Encoding UTF8` writes in Windows PowerShell 5.1) puts three invisible bytes at the
start, and the app reads them as part of the first line. That does no harm when the file starts with a
comment, like the built-in themes, but if it starts with `theme`, `palette` or `colors`, that line is ignored.

Switch themes with `F2`, from the palette (`Ctrl+K` → "theme: …") or in Settings → Appearance.

Prefer clicking to typing? The [theme builder](https://rshacudevidro.github.io/larperCord/theme-builder.html) on the site
starts from any built-in theme, edits colors, fonts and layout with a live preview, checks contrast and gives you the `.kdl`.
It can also take the colors of a BetterDiscord or Vencord theme. Themes other people made are in the
[community gallery](https://rshacudevidro.github.io/larperCord/community-themes.html), and
[Sharing your theme](#sharing-your-theme) explains how to add yours.

## Minimal example

```kdl
theme "meu-tema" description="Servidores embaixo, chat em cima." preview=classic
palette "wal"                      // uses pywal colors (optional)

colors {
    accent "wal:4"
    surface "mix(wal:0, black, 0.2)"
}

layout {
    column {
        row flex=1 {
            channel-list width=240 bg=sidebar
            column flex=1 {
                messages flex=1
                composer height=46 inset-x=16 inset-y=4
            }
        }
        guild-bar height=60 orientation=horizontal
    }
}
```

## Top-level nodes

| Node | What it does |
|---|---|
| `theme "name" description=… author=… preview=…` | metadata. `preview` picks the thumbnail in settings: `classic`, `glass`, `terminal`, `bubbles`, `zen`, `mirror`, `office`, `desktop` |
| `palette "wal"` or `palette "#hex" …` | the 16 base colors (`wal:0` … `wal:15`). Without it, a default palette is used |
| `colors { token "expression" … }` | overrides color tokens (list below) |
| `roles "color" …` | up to 8 role colors (usernames, server icons) |
| `fonts ui="Inter" mono="JetBrains Mono" size=16` | families and base size. On Linux fontconfig resolves them; on Windows see [Fonts on Windows](#fonts-on-windows) |
| `metrics radius=6 motion-style=spring motion-speed=1` | default rounding of rows and buttons, and how the interface moves ([Motion](#motion)) |
| `window transparent=#true` | transparent window background. On Linux your compositor (Hyprland, KDE…) can blur what's behind it. On Windows the app doesn't ask the system for blur, so there's none |
| `styles { style "name" … }` | named styles to use with `style=name` |
| `parts { part "name:state" … }` | the pieces inside the components, per state ([Parts and states](#parts-and-states)) |
| `layout { … }` | the interface tree (a single child at the root) |
| `extends "classico"` | starts from another theme and changes only what's different ([details](#building-on-another-theme)) |
| `vars { name value … }` | values used as `$name` ([details](#variables)) |

`palette "wal"` reads pywal's 16 colors from `~/.cache/wal/colors` (always under `$HOME`, even when
`XDG_CACHE_HOME` is set). On Linux the app also watches that file, so the theme follows your wallpaper. On
Windows it only looks there when the `HOME` variable is set (`%HOME%\.cache\wal\colors`; pywal on Windows writes
to `%USERPROFILE%\.cache\wal`). It doesn't watch the file there: new colors show up the next time a theme file is
saved or the app opens. Without the file, the default palette is used. To set `HOME` on Windows, in PowerShell:
`[Environment]::SetEnvironmentVariable('HOME', $env:USERPROFILE, 'User')`. Then quit larperCord (**Quit** in the
tray icon's menu) and open it again from the Start menu.

### Motion

`metrics motion-style=` picks how things move in the whole app: `spring` (the default) lets what moves or
grows pass the mark by about 3% and come back, `ease` settles without passing it, and `none` turns the
animations off, the same as Settings → Accessibility → Reduce motion. `motion-speed=` multiplies the speed of every animation,
from `0.5` (half as fast) to `2` (twice as fast). Both work with `when=`, so a theme can offer a calmer mode as
an option:

```kdl
options { option "calmo" label="Calm" default=#false }
metrics motion-style=none when=calmo
```

The animations only run while something is changing: when nothing moves, the app goes back to sleeping.

## Colors

Expressions accepted anywhere a color is asked for:

```
"#df68ad"   "#df68ad80"   "#fff"   "#fff8"
"wal:4"                    palette color
"@surface"                 another token (already defined)
"mix(a, b, 0.3)"           blend
"alpha(a, 0.5)"            transparency
"lighten(a, 0.1)"  "darken(a, 0.2)"
white  black  transparent
```

Tokens: `bg` `rail` `sidebar` `surface` `elevated` `overlay` `text` `muted` `faint` `accent`
`accent-text` `border` `hover` `selected` `online` `idle` `dnd` `danger` `mention` `link`
`code-bg` `bubble-self` `bubble-self-text` `bubble-other` `shadow`.

## Styles

```kdl
styles {
    style "card" bg="@surface" radius=18 border="@border" border-width=1.5 glow="@accent" shadow=16
}
```

`glow` is the border color when the mouse is over it. `shadow` is the shadow size.
For a plain background with no named style, use it directly on the node: `bg=sidebar radius=12`
(`bg` on the node also accepts an expression: `bg="alpha(@accent, 0.4)"`).

In addition, styles **and layout nodes** can have the primitives from the section
[Beyond the flat rectangle](#beyond-the-flat-rectangle): gradient, pattern, grain, vignette, inner
shadow, per-side border.

## Layout

Containers: `row` (horizontal), `column` (vertical), `stack` (one on top of another).

| Property | Effect |
|---|---|
| `width=` / `height=` | fixed size along the parent's axis |
| `flex=` | weight in the leftover space (default 1) |
| `gap=` `padding=` `padding-x=` `padding-y=` | spacing (containers) |
| `inset-x=` `inset-y=` | inner margin of a component |
| `max-width=` | limits the width and centers |
| `hide-below=` | hides when the window is narrower than this |
| `hide-below-height=` | hides when the window is shorter than this |
| `only-below-height=` | shows only when the window is shorter than this (a compact version of a tall header) |
| `show=#false` | hides |
| `style=` / `bg=` `radius=` | the node's background |
| `font=mono` / `font=ui` / `font="Liberation Serif"` | the component's font: the mono one, the interface one or **any installed family** (on Windows, see [Fonts on Windows](#fonts-on-windows)) |
| `c-<token>=color` | overrides a color token **on this node and its children** (e.g. `c-text="#fff"` on a dark sidebar) |

The child of a `row` that has a fixed `width=` and holds `channel-list` or `member-list` is resizable: the app draws a drag handle on the side facing the row's `flex` sibling, and the width people choose is added to the one you set. Without a `flex` sibling there's no handle.

## Fonts on Windows

Windows has no fontconfig, so a family name works differently there. The app only looks in `C:\Windows\Fonts`:

1. First, a file named after the family in lowercase, with no spaces, ending in `.ttf`: `Segoe UI` → `segoeui.ttf`,
   `Georgia` → `georgia.ttf`, `Cascadia Code` → `cascadiacode.ttf` (Windows 11). That one file is used for every
   weight, so bold and italic look like the regular.
2. Otherwise, the system font of the same kind, with real bold and italic. Names with `mono`, `code`, `consol`,
   `courier` or `term` get Consolas (or Courier New). Names with `serif`, `georgia`, `times`, `garamond` or
   `playfair`, and no `sans`, get Georgia (or Times New Roman). `DejaVu Sans` and `DejaVu Sans Mono` get Segoe UI
   Symbol. Anything else gets Segoe UI (or Arial, then Tahoma). Emoji come from Segoe UI Emoji.

So the defaults, `Inter` and `JetBrains Mono`, show as Segoe UI and Consolas, and `font="Liberation Serif"` shows as
Georgia. Installing a font usually doesn't change this. Font files keep names like `JetBrainsMono-Regular.ttf`, and
fonts installed only for your user (the Windows default, in `%LOCALAPPDATA%\Microsoft\Windows\Fonts`) aren't
searched. For a theme that looks right on both systems, use font names that say what they are (with `Mono` or
`Serif` in them), and check the theme with Segoe UI, Consolas and Georgia.

## Components

| Component | Properties |
|---|---|
| `guild-bar` | `variant=bar\|dock\|list` `icon-style=fill\|soft\|outline` `orientation=vertical\|horizontal` `shape=circle\|squircle\|square\|text` `size=48` `labels=#true` `home=#false` `indicators=#false` |
| `channel-list` | `variant=discord\|tree\|pills` `header=#false` |
| `user-panel` | `variant=discord\|tty` |
| `header` | `variant=discord\|minimal\|tty` `divider=#false` |
| `tabs` | `variant=pills\|underline\|tty` |
| `messages` | `variant=cozy\|irc\|bubbles` `avatar=circle\|squircle\|square\|none` `avatar-size=40` `spacing=16` `font-size=` `call-style=` `call-tint=0.22` ([call screen](#the-call-screen)) |
| `composer` | `variant=box\|pill\|prompt` `typing=#false` |
| `member-list` | `variant=discord\|tty` |
| `status-bar` | `variant=pills\|tty\|plain` `items="conn ping ram frame voice spacer theme keys clock"` (also `me mic deaf`: your status and the mute/deafen buttons with the device menu, for layouts without a `user-panel`) |
| `label` | `text=` `size=` `weight=regular\|medium\|semibold\|bold` `color=token` `align=left\|center\|right`, plus [display typography](#display-typography-in-label) |
| `shape` | circle, ring, arc, rounded rectangle, line, SVG path ([details](#shape-and-rule)) |
| `rule` | plain, dashed, double, newspaper or ornamented rule ([details](#shape-and-rule)) |
| `starfield` `orbit` `aurora` `dunes` `topography` `radar` `rain` `matrix` `waves` `particles` | [procedural backgrounds](#procedural-backgrounds) (first child of a `stack`) |
| `wallpaper` | the picture the user chose in Settings, or nothing ([details](#wallpaper)) |
| `window-controls` | the three window buttons, which really work: close, minimize, maximize. `size=12` `gap=8` `color=` `color2=` `color3=` `align=` |
| `logo` | `variant=ascii\|wordmark` `size=` |
| `topbar` | top bar (tabs, search, help) |
| `crt` | `spacing=3` `strength=0.08` |
| `spacer` | empty space |

A name that doesn't exist shows up with a red border and the file line, to make it easy to spot.

### The call screen

Clicking a voice channel replaces the chat with a grid of one tile per person, drawn by the `messages` component, so it follows the theme:

| Property | Effect |
|---|---|
| `call-style="card"` | a named style for each tile: background, gradient, border, shadow, glow, sheen, grain. Without it, the tile uses `elevated` with a thin `border` |
| `call-tint=0.22` | how much of each person's photo color goes into the tile background, from `0` (only the theme) to `1` |
| `avatar=` | the shape of the photos in the tiles, the same as in the messages (`none` becomes a circle there) |

The name and activity use `text`, switching to white or near black when the photo color makes `text` hard to read. The speaking ring uses `online`, and the bar of call buttons uses `bg`, `elevated`, `border` and the theme's corners. With `variant=irc` the call is a text list. Example from `vidro.kdl`:

```kdl
messages flex=1 avatar=squircle call-style=card call-tint=0.16
```

## Parts and states

Components draw their inner pieces with the theme's tokens. A `parts` block styles those pieces one by one, and
can change them in each state:

```kdl
parts {
    part "message.author" color="@accent" weight=bold
    part "message:hover" bg="@hover" radius=6
    part "message:mention" bg="alpha(@mention, 0.12)" bar="@mention"
    part "channel.item:selected" bg="@selected" color="@text" radius=4
    part "channel.item:unread" color="@text" weight=bold
    part "member.row:speaking" border="@online"
    part "composer.box" bg="@elevated" radius=12 border="@border"
}
```

Each `part` names a piece, then any states after a `:` (`"channel.item:selected:hover"` applies only when both are
true). What a part doesn't set is drawn the way the component always draws it, so you only write what you want to
change. Colors take the same expressions as everywhere else and are worked out with the current tokens: they follow
light/dark mode, the accent color picked in Settings, the server color and the `c-…` of that part of the layout.
Like `colors`, a `parts` block can have `mode=`, `when=` and `unless=`, and a theme can have several.

To find the name of a piece, open the Inspector (`F12`), pick it on the screen and look at **Theme part** in the
Theme section: it shows the name with the states it has right now, ready to paste (`channel.item:hover:selected`).
[`community/studio-ink.kdl`](community/studio-ink.kdl) uses most of the list below.

| Part | States | Properties | What it is |
|---|---|---|---|
| `message` | `self` `hover` `mention` | `bg` `border` `border-width` `radius` `bar` `bar-width` `opacity` | a whole message row, behind the avatar, the name and the text |
| `message.author` | `self` `hover` `mention` | `color` `weight` | the author's name (the nick column in irc) |
| `message.time` | `self` `hover` `mention` | `color` | the time of the message |
| `message.body` | `self` `hover` `mention` | `color` | the text of the message |
| `message.reply` | `self` `hover` `mention` | `color` | the line that quotes the message being replied to |
| `channel.item` | `muted` `hover` `unread` `mention` `selected` | `bg` `color` `border` `border-width` `radius` `bar` `bar-width` `opacity` `weight` | a channel row of a server; `color` and `weight` are the name's |
| `channel.category` | `hover` | `bg` `color` `border` `border-width` `radius` `weight` | a category header in the channel list |
| `channel.unread` | | `color` | the unread marker of a channel row |
| `channel.badge` | | `bg` `color` | the count of unread pings on a channel row |
| `channel.voice-member` | `self` `hover` `speaking` | `bg` `color` `border` `border-width` `radius` `weight` | someone in a voice channel, listed under it |
| `member.row` | `self` `offline` `hover` `speaking` | `bg` `border` `border-width` `radius` `bar` `bar-width` `opacity` | a row of the member list |
| `member.name` | `self` `offline` `hover` `speaking` | `color` `weight` | the name in a member row |
| `member.role-header` | | `color` `weight` | a group heading of the member list (ONLINE — 3) |
| `composer.box` | | `bg` `border` `border-width` `radius` | the message box |
| `composer.placeholder` | | `color` `weight` | the hint in the empty message box |
| `composer.counter` | | `color` `weight` | the character count above the message box near the limit (over it, always the danger color) |
| `composer.toolbar` | `hover` | `bg` `color` `border` `border-width` `radius` | the formatting bar over selected text in the message box; color is the buttons' ink, hover the button under the mouse |
| `member.platform` | | `color` `opacity` | the icons of where someone is connected (desktop, mobile, web, console) next to the name; `opacity=0` hides them |
| `member.count` | | `color` `opacity` `weight` | the online and total member count at the top of a server's member list |
| `channel.typing` | | `color` `opacity` | the dots on a channel or DM row while someone else is typing there |
| `channel.draft` | | `color` `opacity` | the pencil on a channel, thread or DM row with unsent text in the message box; `opacity=0` hides it |
| `guild-bar.counter` | `hover` | `color` `opacity` `weight` | the online friends and server counts under the Direct Messages button |
| `profile.theme` | | `border` `border-width` `radius` `opacity` | the two-color Nitro theme of a profile card and full profile; `opacity` is how much of the profile's colors shows (0 keeps the app's look), `border` replaces the frame in the profile's raw colors |
| `member.nameplate` | `self` `offline` `hover` | `opacity` `radius` | the nameplate art behind a name in the member list and the DM list; `opacity=0` hides it |
| `name.style` | `hover` | `opacity` | a Nitro display name style (font, colors and effect); `opacity` is how strong the colors and the effect are, 0 draws names plain |
| `name.tag` | `hover` | `bg` `color` `border` `border-width` `radius` `opacity` | the server tag next to a name in chat, the member list and profiles; `opacity=0` hides it |
| `popup` | | `bg` `border` `border-width` `radius` | the box of every popup, dialog and menu (the mixer, the soundboard, the inbox, a right-click menu); `radius=0` gives square corners |
| `popup.header` | | `bg` `color` `border` `border-width` `weight` | the top of a popup: `color` and `weight` are the title's, `border` the line under it, `bg` a band behind it |
| `popup.icon` | | `bg` `color` `radius` `opacity` | the small icon by a popup's title: `bg` is the square behind it, `color` the drawing; `opacity=0` hides it |
| `popup.close` | `hover` | `bg` `color` `radius` | the close button in the corner of a popup; `bg` shows with the mouse over it |
| `popup.footer` | | `bg` `border` `border-width` | the bottom band of a dialog with its buttons; `border` is the line above it |
| `popup.button` | `hover` | `bg` `color` `border` `border-width` `radius` `weight` | the main button of a dialog (Save, Create, Send); the others stay plain |
| `guild-bar.dm` | `hover` | `border` `border-width` `opacity` | an unread DM or group shown under the Direct Messages button (its picture and its count); `opacity=0` hides them, `border` draws a ring around each picture |

Every part works in every variant of its component (`messages`: cozy, irc, bubbles; `channel-list`: discord, tree,
pills; `member-list`: discord, tty; `composer`: box, pill, prompt), with these details:

- `message`: with `variant=bubbles` the row is the whole line behind the bubble; the bubble keeps the `bubble-self`
  and `bubble-other` tokens. `bar` goes on the side where the text starts: on the right for a message that starts in a
  right-to-left script (Arabic, Hebrew). Without a `bg` of its own, a message that pings you keeps the app's
  highlight, and `radius` rounds it too.
- `message.author`: your own messages have no name in bubbles. In irc the nick column keeps its width.
- `message.time`: next to the name and, with the mouse over a follow-up line, by the avatar (cozy); `[hh:mm]` (irc);
  beside the bubble, with the mouse over it (bubbles).
- `message.body`: the base color of the text. Links, mentions, code and quotes keep their colors, system lines stay
  `muted` and a message still being sent stays half transparent.
- `message.reply`: the quoted text (the name keeps its role color); with the mouse over it, it turns `text`.
- `channel.item`: only the rows of a server's channels, not the DM list or threads. In `variant=tree` the whole line
  (`├ # name`) takes `color`. `bar` is a straight stripe: on round rows (`pills`) keep `radius` small. Without a part
  the selected row has one background that slides from the old row to the new one (Settings → Animations →
  Selection); a `:selected` rule with `bg`, `border` or `bar` draws the selection itself, and each row fades its own.
- `channel.unread`: the pill at the edge (discord), the dot (pills) or `●` (tree).
- `channel.badge`: in `variant=tree` the count is plain text, `(3)`, drawn in the `bg` color.
- `channel.voice-member`: `border` goes around the row; the green ring on the photo of whoever talks stays.
- `composer.box`: with `variant=prompt`, `bg` fills the line and `border` takes the place of the rule above it. The
  text you type keeps `text`.
- `composer.placeholder`: box and pill (prompt shows the prompt, not a hint).
- `composer.counter`: shows from 80% of the account's limit (2000 characters, 4000 with Nitro); from 95% it turns
  `idle` and over the limit `danger`, whatever the part says.
- `composer.toolbar`: `bg`, `border` and `radius` are the bar's; `color` is the ink of the buttons. With `:hover`,
  `bg` is the button under the mouse and `color` its ink.
- `member.platform`: in the member list (discord and tty), the DM list, a DM's profile panel and under the picture in
  profiles. Without `color` the icons take the person's status color.
- `member.count`: only the member list of a server (a group shows its own heading).
- `channel.typing`: server channels and the DM list, in every `channel-list` variant.
- `channel.draft`: server channels, threads and the DM list, in every `channel-list` variant; the open conversation shows its text in the box instead.
- `guild-bar.counter`: `guild-bar` in the vertical bar and `variant=list`; the green dot of the friends count keeps
  the `online` token. Settings → Appearance → "Counters in the server bar" turns them off for everyone.
- `guild-bar.dm`: the pictures stack under the button in the vertical bar (up to 5), follow it in the horizontal bar
  (up to 3) and get a row each in `variant=list`; `shape=text` shows them as tabs (`@name(2)`). The red count on the
  Direct Messages button itself (the total) stays even with `opacity=0`.
- `profile.theme`: the profile card, the full profile and the preview in Settings → My Account. The text, the panels
  and the buttons inside follow the profile's colors (always readable over both ends of the gradient); `opacity=0.5`
  meets the app's colors halfway. `border-width` is the frame (4 when not set).
- `member.nameplate`: the art sits on the right at the row's height, over the palette color; with the mouse over the
  row the animated version plays (not with Reduce motion). Rows of people offline show it dimmer.
- `name.style`: profiles always show the colors and the effect; chat, the member list and the DM list show the font
  and, with the mouse over the row, the colors and the effect, like Discord. Effects ImGui can't draw exactly
  (neon, toon, pop, glow, prism, gummy) are close approximations, and a font that isn't installed uses the closest
  of the app's own.
- `name.tag`: `bg` and `color` are the pill's; in a profile with a theme it takes the profile's colors.
- `popup` and the rest: without them the box is `overlay` with `border`, a soft `shadow` and corners a little rounder than `metrics radius=`. A popup opened by a button points at it with a small arrow in the box's colors. When `fonts ui=` is the same family as `mono=` (the terminal themes), popups look like a text interface: square corners, a hard drop shadow, `[x]` to close and `[ OK ]` buttons, with no icon square.

### States

From the weakest to the strongest:

`self` < `muted` < `offline` < `hover` < `unread` < `mention` < `selected` < `speaking`

| State | When |
|---|---|
| `self` | your own message, or your own row in a list |
| `muted` | a channel you muted (or can't open) |
| `offline` | a member who is offline |
| `hover` | the mouse is over it |
| `unread` | a channel with unread messages (not when muted) |
| `mention` | a message that pings you, or a channel with unread pings |
| `selected` | the open channel |
| `speaking` | someone talking in the voice call you are in |

When a piece is in several states at once, each property comes from the strongest state that sets it, and the rest
from the part without a state. A rule with several states (`channel.item:selected:hover`) applies only when all of them
are true, after the rules of its strongest state alone. Two rules with the same states: the one further down wins.

### Properties

| Property | Value | What it does |
|---|---|---|
| `bg` | color | background (replaces the app's own for that state) |
| `color` | color | text color |
| `border` | color | border all around |
| `border-width` | number, 0.5 to 8 | border thickness in pixels (1 when not set) |
| `radius` | number, 0 to 64 | rounding of the background and the border (the component's own when not set) |
| `bar` | color | a stripe along the side where the text starts |
| `bar-width` | number, 1 to 16 | stripe thickness in pixels (3 when not set) |
| `opacity` | number, 0 to 1 | opacity of everything drawn in the part |
| `weight` | `regular` `medium` `semibold` `bold` `italic` | font weight (on Windows a font found by its file name has a single weight: [Fonts on Windows](#fonts-on-windows)) |

Numbers outside the range are brought into it. There's no `padding`: rows keep their size, so a click lands where it
always did. An unknown part, state or property, a state the part doesn't have (`member.row:unread`) and an invalid
color are errors: the notice shows `file:line` and the previous theme stays.

Cost: the block is worked out once, when the theme loads, into a table with every part in every combination of
states; drawing a piece is one lookup in it. A theme without `parts` doesn't go through any of this.

## Beyond the flat rectangle

Everything here is optional, works in a `style "…"` or directly on a layout node, and the colors are expressions
(`"alpha(@accent, 0.4)"`, or just the token name). They are evaluated with the current tokens, so they
follow light/dark mode, the chosen accent color and the `c-…` of that part of the layout.

```kdl
styles {
    style "painel" radius=10 \
        gradient="alpha(@elevated, 0.9) alpha(@surface, 0.75)" gradient-angle=90 \
        pattern=dots pattern-color="alpha(@text, 0.05)" pattern-size=16 pattern-width=1 \
        grain="alpha(@text, 0.04)" vignette="alpha(black, 0.3)" vignette-size=0.55 \
        inner-shadow="alpha(black, 0.2)" inner-shadow-size=14 \
        border-gradient="@accent transparent @border" border-gradient-angle=70 border-width=1 \
        border-bottom="@border" border-bottom-width=2 \
        hover-bg="alpha(@accent, 0.05)"
}
layout { column gradient="@bg @rail" grain="alpha(@text, 0.05)" { … } }
```

| Property | What it does |
|---|---|
| `gradient="a b"` or `"a b c"` | gradient of 2 or 3 colors (separated by spaces) |
| `gradient-angle=90` | degrees: `0` from left to right, `90` from top to bottom (default) |
| `pattern=dots\|lines\|grid\|diagonal` | repeating pattern; requires `pattern-color` |
| `pattern-size=16` `pattern-width=1` | distance between repeats and stroke thickness (or dot radius) |
| `grain=color` | grain: fine noise, tinted by this color |
| `vignette=color` `vignette-size=0.55` | darkens (or tints) the edges; `size` is where it starts, from 0 (center) to 1 (corners) |
| `inner-shadow=color` `inner-shadow-size=14` | inward shadow |
| `border-gradient="a b c"` `border-gradient-angle=` `border-width=` | gradient border |
| `border-top=color` `border-right=` `border-bottom=` `border-left=` | border on that side only |
| `border-top-width=2` (same for the other sides) | thickness of that side (default: `border-width`, or 1) |
| `hover-bg=color` | background drawn on top when the mouse is over it, with a transition |
| `drop-shadow=color` `drop-shadow-size=32` `drop-shadow-y=10` | soft, **hollow** shadow: it doesn't darken what's under a translucent panel (the old `shadow=` does) |
| `corners=left\|right\|top\|bottom` | which corners the fill rounds: a window of two side-by-side panels |
| `border=color` | full border, to use directly on a node (in styles, it already exists) |

Cost: a 2-color gradient is just vertices. Grain, pattern, vignette and 3-color gradients are tiny textures
generated **once** and repeated: one quad per frame, no noise recalculated. A theme that doesn't
use any of this doesn't go through this code.

Very strong grain gets in the way more in dark mode than in light mode. When the value needs to change with the mode,
use separate styles: `styles mode=light { style "pagina" grain="alpha(@text, 0.07)" }` and
`styles mode=dark { style "pagina" grain="alpha(@text, 0.025)" }`. A node can also appear in only one
mode: `when=modo-claro`, `when=modo-escuro`.

## Display typography in `label`

```kdl
// Real tracking: no "O R B I T A L" with spaces.
label text="ORBITAL" tracking=8 size=15 weight=bold font=mono

// Runs: different color, weight, size and font on the same line, on the same baseline.
label height=38 size=9 color=muted font=mono span-gap=9 {
    span "01" size=18 color=accent
    span "CANAIS" en="CHANNELS" tracking=3
}

// Effects.
label text="larperCord" size=40 shadow="alpha(black, 0.5)" shadow-x=2 shadow-y=2
label text="larperCord" size=40 shadow="alpha(@accent, 0.4)" shadow-blur=3   // glow
label text="larperCord" size=40 color=bg outline=accent outline-width=2
label text="larperCord" size=40 text-gradient="@text @accent" text-gradient-angle=0
```

| Property | What it does |
|---|---|
| `tracking=` | extra space between letters, in pixels (can be negative) |
| `color=` | also accepts an expression: `color="alpha(@text, 0.7)"` |
| `text-en=` (`en=` on `span`) | English version of the text |
| `span "text"` | a piece of the line; `size` `weight` `color` `font` `tracking` inherit from `label` |
| `span-gap=` | space between spans |
| `shadow=color` `shadow-x=` `shadow-y=` `shadow-blur=` | shadow; with `blur` it becomes a soft halo |
| `outline=color` `outline-width=` | outline |
| `text-gradient="a b"` `text-gradient-angle=` | gradient on the text (default: horizontal) |

A `label` with none of this stays the same, on the same path as always. Effects draw the text more
times: save them for titles and wordmarks.

## `shape` and `rule`

Shapes and rules that are actually drawn, instead of Unicode characters. Pile them up in a `stack` to compose.

```kdl
stack width=28 {
    shape kind=ring size=22 thickness=1 color="alpha(@accent, 0.35)"
    shape kind=arc size=22 thickness=1.6 start=-150 sweep=250 color=accent dot="@text" dot-size=2.4
    shape kind=circle size=6 color=accent
}
shape kind=rounded radius=6 color=accent fill="alpha(@accent, 0.1)" thickness=1
shape kind=line angle=30 thickness=2 color=border
shape kind=path width=28 viewbox="0 0 24 24" fill=accent d="M12 2 L22 20 H2 Z"

rule height=1 color=border
rule height=1 kind=dashed dash=3 gap=3 color="alpha(@accent, 0.45)"
rule height=7 kind=oxford color=text                                 // thick line over thin line
rule height=11 kind=double color=text ornament=star ornament-color=accent ornament-size=11
rule height=20 ornament-text="§" ornament-size=16 font="Liberation Serif"
rule width=1 vertical=#true color=border
rule height=1 fade=#true color=accent                                // fades out at the ends
```

| `shape` | |
|---|---|
| `kind=` | `circle` `ring` `arc` `rounded` `line` `path` |
| `color=` `thickness=` | stroke color and thickness |
| `size=` | diameter (default: the node's shorter side); on `line`, the length; on `path`, the side of the square the `viewbox` fits in (default: the whole node) |
| `fill=` | fill of `ring`, `rounded` and `path` |
| `start=` `sweep=` | start and opening of the `arc`, in degrees |
| `dot=color` `dot-size=` | a dot at the tip of the `arc` |
| `radius=` | corners of `rounded` |
| `angle=` | tilt of the `line`, in degrees |
| `align=left\|center\|right` `offset-x=` `offset-y=` | position inside the node |
| `d=` | the `path`: SVG path data (below) |
| `viewbox="x y w h"` | the part of the path's coordinates that fits in the node, keeping the proportions (default: the path's own bounds) |
| `fill-rule=nonzero\|evenodd` | which parts of a `path` that crosses itself or has holes get filled (default `nonzero`) |

### `shape kind=path`

Icons and ornaments as vectors, with the path data of an SVG file:

```kdl
// A ring with a hole: two circles, the inner one cut out by evenodd.
shape kind=path size=20 viewbox="0 0 24 24" fill=accent fill-rule=evenodd \
    d="M12 1 A11 11 0 1 1 12 23 A11 11 0 1 1 12 1 Z M12 6 A6 6 0 1 0 12 18 A6 6 0 1 0 12 6 Z"
// Only the outline: no `fill`, so the path is stroked with `color` (accent by default).
shape kind=path height=24 viewbox="0 0 24 24" thickness=1.5 color=muted d="M3 12 C 8 4, 16 20, 21 12"
```

The commands are those of SVG: `M` move, `L` line, `H` horizontal and `V` vertical line, `C` and `S` cubic
curves, `Q` and `T` quadratic curves, `A` elliptical arc and `Z` close. An uppercase letter takes absolute
coordinates and a lowercase one takes them relative to the current point. Numbers can be separated by spaces or
commas (`M10,10 l5-5`). Without `fill`, the path is stroked; with `fill`, it is filled, and also stroked when
the node has a `color`.

The path is read once, when the theme loads, and turned into straight lines precise enough to stay smooth at
2048 pixels. The fill becomes a mask made once for each size. A path takes up to 1024 commands and 4096
points after the curves are flattened. A mistake stops the theme with the line of the `shape` and the
character of `d` where the problem is.

| `rule` | |
|---|---|
| `kind=` | `solid` `dashed` `dotted` `double` `oxford` |
| `color=` `thickness=` | color and thickness |
| `dash=` `gap=` | size of the dash and of the gap on `dashed` |
| `vertical=#true` | from top to bottom (give the node a `width=`) |
| `fade=#true` | fades out at both ends |
| `ornament=` | `diamond` `dot` `ring` `star`, in the middle of the rule |
| `ornament-text=` | a character in the middle, instead of the shape (uses the node's `font=`) |
| `ornament-color=` `ornament-size=` `ornament-gap=` | color, size and the gap in the rule around it |

## Procedural backgrounds

They go as the first child of a `stack`, behind everything else. They are **static by default**: generated
once, they stay in a texture, and a static theme doesn't wake the app.

```kdl
layout {
    stack {
        starfield color="alpha(@muted, 0.75)" color2="alpha(@accent, 0.8)" density=1.1
        orbit center-x=0.73 center-y=0.4 rings=7 color="alpha(@accent, 0.4)" color2=accent
        column { … panels … }
    }
}
```

| Component | Colors | Properties |
|---|---|---|
| `starfield` | `color` distant stars, `color2` the near ones | `density=1` |
| `orbit` | `color` the orbits, `color2` the moons | `center-x=0.7` `center-y=0.35` `rings=6` |
| `aurora` | `color` and `color2`, one for each curtain | |
| `dunes` | `color`, `color2`, `color3`: hills from back to front (the sky is the `gradient` of the surrounding node) | |
| `topography` | `color` | `levels=14` (how many contour lines) |
| `radar` | `color` rings, `color2` the sweep | `center-x=0.5` `center-y=0.5` `rings=5` |
| `rain` | `color` far drops, `color2` the near ones | `density=1` `angle=10` (the wind's tilt, from -45 to 45 degrees) |
| `matrix` | `color` the trails, `color2` the bright head of each column | `density=1` |
| `waves` | `color` the waves, `color2` the crests | `lines=9` (from 2 to 24) |
| `particles` | `color` fine dust, `color2` large blurred discs | `density=1` |

All of them accept `seed=` (a different drawing), and all except `topography` accept motion:
`motion=#true`, or better `motion="$opcao"`, so the user can choose, and `motion-fps=10` (15 at most).
Motion only shifts the texture or redraws a small piece, and it stops on its own with "Reduce motion" and
with the window minimized or out of focus.

The mask is only shape: the color comes at draw time. Switching mode or accent color generates nothing
new. Only `orbit` and `radar` depend on size, and they are rebuilt once when the window stops changing.
The characters of `matrix` are drawn by the app (digits and katakana-like strokes), so they don't depend on
any font. In motion, its columns fall at four different speeds.

**Contrast first.** Text never sits directly on a strong background: put a translucent panel in
between (`gradient="alpha(@surface, 0.9) alpha(@surface, 0.76)"`) and check both modes. Use colors
derived from tokens: `@muted` in dark mode is light stars, and in light mode it becomes ink on paper.

## Wallpaper

The picture comes **only** from the user's own computer: Settings → Appearance → **Wallpaper** →
**Choose image…** (PNG, JPEG, WebP or BMP, up to 8192 pixels per side). The path is saved in `settings.kdl` and the
picture never leaves the computer. A theme can't point to a file or an address: `src=` on a `wallpaper` is an
error. **Remove** takes it away, **Dim** darkens it toward the theme's `bg`, and **Fit** chooses how it fills
the space: **Theme** (the node's `fit=`, or `cover` in a theme without one), **Fill** (`cover`), **Whole**
(`contain`), **Tile** or **Center**. Both are saved in `settings.kdl` (`wallpaper_dim`, `wallpaper_fit`).

A theme says where the picture goes with a `wallpaper` node, the first child of a `stack`, like the procedural
backgrounds. When the user has no picture, it draws nothing and the theme looks as it always did:

```kdl
layout {
    stack gradient="@bg @rail" {
        wallpaper fit=cover dim=0.35 blur=6
        row { … translucent panels … }
    }
}
```

| Property | What it does |
|---|---|
| `fit=cover\|contain\|tile\|center` | `cover` fills the node and crops the excess (default); `contain` shows the whole picture; `tile` repeats it at its own size; `center` puts it in the middle at its own size. The user's **Fit** wins over it, except on **Theme** |
| `dim=0` | how much it darkens toward `bg`, from 0 to 1. It's the theme's minimum: the user's **Dim** can only darken further |
| `blur=0` | blur radius, in pixels. It's made once, on a small copy of the picture, never per frame |
| `opacity=1` | the picture's opacity (what's behind the node shows through) |
| `radius=0` | rounded corners |

**Themes without `wallpaper`**, like the bundled ones, work with a picture too: it goes behind the whole layout
and the backgrounds of the layout's nodes become translucent, only as far as `text` keeps 7:1 contrast and
`muted` keeps 4.5:1 (or what they had without a picture) over the brightest and the darkest parts of the
picture. When even opaque panels aren't enough, the picture is darkened more. The theme's procedural background
steps aside while there's a picture. To keep a theme free of the user's picture, add a `wallpaper show=#false`.

The picture is read in the background, shrunk to the size that covers the window (the full-size image doesn't
stay in memory) and drawn as a still texture: it never asks for frames. When the window grows past the size
that was loaded, it's read again once.

## Light and dark

Every theme has both versions. Blocks with `mode=` only apply in one of the modes:

```kdl
colors mode=dark  { bg "#0b0906"; text "#ffcf73" }
colors mode=light { bg "#f4efe2"; text "#2e2412" }
roles mode=light "#7a4a00" "#9c3f10"
```

Without `mode=`, the block applies in both. If the theme doesn't define the light one, it's derived
from the palette (near-white paper, dark ink and a darkened accent). In the layout, `cl-<token>` and `cd-<token>`
override a color in light only or in dark only. The user chooses in Settings → Appearance
(Dark / Light / Follow system), or on the command line: `--mode claro`.

## Theme options

A theme can offer on/off switches, which show up in Settings → Appearance:

```kdl
options {
    option "crt" label="Efeito CRT" description="Linhas de varredura…" default=#true
    option "verde" label="Fósforo verde" default=#false
}
```

Ways to use the options:

| Where | How |
|---|---|
| hide/show a node | `crt when=crt`, `tabs unless=compacto` |
| boolean property | `banner="$banner"`, `typing="$!digitando"` (the `!` inverts) |
| block of colors, roles, styles | `colors mode=dark when=verde { … }` |
| style | `style "card" sheen="$brilho"` |

The choices are saved per theme in `settings.kdl`: `~/.config/larpercord/settings.kdl` on Linux,
`%APPDATA%\larpercord\settings.kdl` on Windows.

## Custom colors (without editing the `.kdl`)

In **Settings → Appearance → Theme colors** you can replace any color token
(`bg`, `sidebar`, `text`, `accent`, `link`, `bubble-self`…) and the eight role colors with a
free-form hex. It applies only to the **current theme and the current mode** (dark or light), and it takes priority
over the global “Accent color”.

- `#RRGGBB` for an opaque color; `#RRGGBBAA` for a color with transparency.
- Click an item in the grid, paste the hex and press Enter.
- “Clear this color” returns that item to the theme; “Reset theme” erases the theme's choices.
- The choices are kept in `settings.kdl` as `theme-colors "name" mode=dark accent="#…"`,
  so they don't change the theme file.
- Parts that use a fixed `c-…` in the layout (some themes do this to keep contrast) keep
  the file's color; to change those, edit the `.kdl`.

### In English

The interface comes in Portuguese and English. For your theme to look right in both, put the English
version alongside: `label-en=` and `description-en=` on options, and `description-en=` on the `theme` node.
Without them, the Portuguese text shows up.

```kdl
theme "meu-tema" description="Servidores embaixo." description-en="Servers at the bottom."
options {
    option "crt" label="Efeito CRT" label-en="CRT effect" description="Linhas de varredura" description-en="Scanlines"
}
```

## Exclusive features

| Component / property | What it does | Used in |
|---|---|---|
| `channel-list banner=#true` | colored banner with the server name | classico |
| `style … sheen=#true` | glass reflection at the top of the card | vidro |
| `crt` | scanlines + vignette, on top of everything (use it in a `stack`) | terminal, subsolo |
| `logo variant=ascii\|wordmark` | the app logo in ASCII or as text | terminal, subsolo, escritorio |
| `messages ruled=#true margin-line=#true` | ruled paper and red margin | papel |
| `messages ticks=#true typing-bubble=#true` | "Delivered ✓✓" and a typing bubble | bolhas |
| `autohide=#true` (any node) | the component disappears until the mouse gets close | zen |
| `guild-bar variant=bar orientation=horizontal` | horizontal strip of servers at the bottom, no icon zoom | orbital |
| `topbar` | back/forward between tabs, search and help | escritorio, editorial (optional in orbital) |
| `starfield` `orbit`, wordmark with `tracking`, translucent panels | console in the middle of the stars; in light mode, a star chart | orbital |
| `grain`, `rule kind=oxford`, `label` with `span` | grainy paper, masthead, newspaper rules | editorial |
| `aurora`, `border-gradient`, `grain` | light behind frosted glass | vidro |
| `pattern=grid`, `radar`, `topography` | oscilloscope graticule; optional radar and map | terminal |
| `dunes`, `window-controls`, `corners`, `drop-shadow`, `guild-bar variant=dock` | desktop with a floating window, translucent sidebar and Dock | cupertino |
| `topography`, `pattern=diagonal`, `shadow-x` | tunnel map, hazard tape, sign with chromatic aberration | subsolo |
| `shape kind=arc`, `topography`, `grain` | enso and raked sand | zen |
| `shape kind=ring`, `pattern=dots`, `rule kind=oxford`, `ornament-text` | binder holes, dotted page, index | papel |
| `aurora`, `pattern=dots`, `drop-shadow` | cards floating over a colored background | bolhas |

## The bundled themes

- [`classico.kdl`](classico.kdl): the familiar layout
- [`vidro.kdl`](vidro.kdl): translucent cards with compositor blur
- [`terminal.kdl`](terminal.kdl): tmux + IRC in amber phosphor
- [`subsolo.kdl`](subsolo.kdl): underground hacking terminal, acid green, ultraviolet and scanlines
- [`orbital.kdl`](orbital.kdl): ship console among the stars, with numbered systems, a command prompt and a server strip at the bottom
- [`editorial.kdl`](editorial.kdl): printed magazine on grainy paper, serif masthead between rules and an index on the right
- [`bolhas.kdl`](bolhas.kdl): light, with chat bubbles
- [`zen.kdl`](zen.kdl): one central column and nothing else
- [`papel.kdl`](papel.kdl): serif and mirrored
- [`escritorio.kdl`](escritorio.kdl): Slack-style, shows off `c-…` and `variant=list`
- [`cupertino.kdl`](cupertino.kdl): Mac-style desktop, with wallpaper, floating window, traffic lights and Dock

The tests (`zig build test`) load every built-in theme and build the layout of each one.
To share a theme of your own, send it to the community gallery (next section).

## Building on another theme

`extends` starts from another theme and changes only what's different. The base can be a bundled theme or another
file in your themes folder, by name:

```kdl
theme "classico-rosa" description-en="Classico with a pink accent."
extends "classico"
colors { accent "#e0218a" }
```

That's a whole theme: the layout, the styles, the fonts and the other colors come from `classico`. How the two
files are joined:

| Node | Rule |
|---|---|
| `theme` | the name, descriptions, author and license are the child's; the base's `preview` stays if the child doesn't set one |
| `palette`, `roles`, `layout` | the child's replace the base's entirely (if the child has any) |
| `colors` | token by token: the child's win, the others stay |
| `fonts`, `metrics`, `window` | property by property |
| `styles` | style by style, and inside a style property by property: `style "card" radius=4` keeps the base's background and border |
| `options` | option by option: an option with the same name replaces the base's, in the same place |
| `vars` | variable by variable (next section) |

`mode=` and `when=` on the base's blocks keep working. The base's styles are read after every `colors` block, so a
base style that uses `@accent` follows the accent the child picks.

A base can extend another one, up to 4 levels. A theme can extend a theme with its own name: `classico.kdl` in your
folder with `extends "classico"` builds on the bundled one (a name that is already in the chain goes to the next theme
with that name). A base that doesn't exist, or a loop (`a` extends `b`, which extends `a`), is an error with the line.

When you save the base, the themes that extend it reload too, if it's in a folder the app watches (the same
folder as the theme, usually).

## Variables

`vars` gives names to values. Use them with `$name` in any property or argument, also inside a color expression:

```kdl
vars {
    gap 8
    card "mix(@surface, @accent, 0.06)"
}
styles { style "card" bg="$card" radius=12 }
layout { row gap=$gap { … } }
colors { hover "alpha($card, 0.5)" }
```

A variable is a number, a string or a color expression, and can use another one. They're replaced when the theme
loads, never while drawing. `vars mode=light { … }` only applies in light mode.

The main use is a base theme with knobs: the base uses `$card` and `$gap`, and a theme that extends it changes only
`vars { gap 12 }`, which also changes the places where the base uses `$gap`.

Variables and [theme options](#theme-options) share `$`: `$name` is a variable when one exists, and the option
otherwise (`$!name` is always an option). A variable with the same name as an option is an error.

## Checking your theme

Every component, property and value the app understands is listed in one place, the theme schema
([`src/theme/schema.zig`](../src/theme/schema.zig)). The app checks each theme against it when it loads: a name it
doesn't know, a property a component doesn't have, a value that isn't one of the choices or a number outside the
range the app accepts. A theme that loaded before still loads: these are **warnings**, and the app shows the first
one for a few seconds when you switch to the theme or save it (the others go to the log). A typo gets a suggestion:
`unknown property 'varient' on messages (did you mean 'variant'?)`.

To see every warning, with the line and the column, check the file from a terminal. It doesn't open a window:

```sh
larpercord --theme-check ~/.config/larpercord/themes/meu-tema.kdl
```

```
meu-tema.kdl:14:18: warning: unknown property 'varient' on messages (did you mean 'variant'?)
meu-tema.kdl:22:9: warning: 'size'=200 is out of range (6 to 72): the app uses 72
```

It loads the file with the app's own loader, in both modes and with the options on and off, so a broken color in
`colors mode=light when=verde` shows up too. It exits with 1 when there's an error; with `--strict`, a warning fails
too (CI checks the bundled and the community themes this way). On Windows, run it from PowerShell in the app's folder:
`.\larpercord.exe --theme-check $env:APPDATA\larpercord\themes\meu-tema.kdl`.

### Strict mode: `theme-api 2`

A theme whose file says `theme-api 2` asks for the strict check: what would be a warning is an **error**, and the app
doesn't load the theme until it's fixed (it says why, with the line, like a syntax error). It's for a theme you're
writing, or for the CI of a theme repository, so a typo never ships. Without that line, or with `theme-api 1`, a
theme works as always: warnings, and it loads.

```kdl
theme-api 2
theme "meu-tema" description-en="My theme."
```

```
meu-tema.kdl:14:18: error: unknown property 'varient' on messages (did you mean 'variant'?)
```

It applies to the file that says it, wherever that file is used: a strict theme can extend a bundled theme (what the
base has stays a warning), and a strict base is strict under any theme that extends it. A version newer than the app
reads (`theme-api 3` in an app that reads up to 2) is an error that asks for a newer larperCord.

The schema is also published as JSON, for editors and tools:
[`docs/assets/site/theme-schema.json`](../docs/assets/site/theme-schema.json) (the site's theme builder reads it).
`larpercord --theme-schema` prints the same JSON. For each component it lists the properties with their type
(`number` with `min`/`max` where the app clamps, `boolean`, `enum` with its `values`, `color`, `style`, `option`…),
the default and a description; `sets` holds the properties every layout node, container or component has.

### In your editor

`larpercord --theme-lsp` is a language server for theme files: the same errors and warnings while you type,
completion (the nodes that fit where the cursor is, the properties of the node, the values after `key=`, color tokens
after `@`, options and variables after `$`) and the description of a node or property when the mouse is over it. It
talks over stdin and stdout, like any language server, and finds the base of `extends` in the file's folder, in your
themes folder and among the bundled themes.

Other programs use KDL too (niri and zellij configs, for example), and the server checks everything it gets as a
theme, so hook it to theme files only where the editor allows it.

**Neovim** (0.11 or newer), in `init.lua`. It starts only for `.kdl` files inside a `themes` folder:

```lua
vim.filetype.add({ extension = { kdl = "kdl" } })
vim.lsp.config("larpercord", {
  cmd = { "larpercord", "--theme-lsp" },
  filetypes = { "kdl" },
  root_dir = function(bufnr, on_dir)
    local path = vim.api.nvim_buf_get_name(bufnr)
    if path:find("[/\\]themes[/\\]") then on_dir(vim.fs.dirname(path)) end
  end,
})
vim.lsp.enable("larpercord")
```

**Helix** already knows `.kdl`. Put this in `.helix/languages.toml` inside your themes folder (only there), or in
`~/.config/helix/languages.toml` (every `.kdl` file):

```toml
[language-server.larpercord]
command = "larpercord"
args = ["--theme-lsp"]

[[language]]
name = "kdl"
language-servers = ["larpercord"]
```

**VS Code** doesn't start a language server on its own: use an extension that runs any command as one (search the
marketplace for "generic LSP client"), with the command `larpercord --theme-lsp`, the stdio transport and the
`kdl` language (or files matching `**/themes/*.kdl`).

On Windows the command is the full path of `larpercord.exe`, for example
`%LOCALAPPDATA%\Programs\larperCord\larpercord.exe`, with the same `--theme-lsp`.

## Sharing your theme

Finished themes can go in the [community gallery](https://rshacudevidro.github.io/larperCord/community-themes.html),
where anyone can see a live preview, open them in the theme builder or download the `.kdl`. The gallery is built from
`themes/community/` in this repository.

1. Make the theme in the [theme builder](https://rshacudevidro.github.io/larperCord/theme-builder.html), or by hand. In the
   builder's **File** tab (or click the file name at the top), fill in the name, the author, a description and the
   license. "Ready for the community gallery?", at the end of that tab, lists anything still missing.
2. Download the `.kdl` with **Export** → **Download .kdl**. The file is named after the theme: "Neon Dusk" becomes
   `neon-dusk.kdl`.
3. Fork the repository, add the file to `themes/community/` and open a pull request. One theme per pull request.

The `theme` node carries the metadata:

```kdl
theme "Neon Dusk" author="your name" description-en="Purple dusk over a dark city." description="Crepúsculo roxo sobre uma cidade escura." license="CC0-1.0" preview=classic
```

| Field | Rule |
|---|---|
| name (the first argument) | up to 48 characters. The file name is the name in lowercase with hyphens (`neon-dusk.kdl`) |
| `author=` | your name or handle, up to 80 characters |
| `description-en=` / `description=` | at least one (English or Portuguese), up to 240 characters each. Both is best |
| `license=` | an open license from the list below, written as its [SPDX identifier](https://spdx.org/licenses/). The app ignores it |
| `preview=` | optional, one of the thumbnails listed in [Top-level nodes](#top-level-nodes) |

The licenses the gallery takes, alone or joined with `AND` / `OR` (`GPL-3.0-or-later OR MIT`): `CC0-1.0`,
`CC-BY-4.0`, `CC-BY-SA-4.0`, `CC-BY-3.0`, `CC-BY-SA-3.0`, `MIT`, `MIT-0`, `ISC`, `0BSD`, `BSD-2-Clause`,
`BSD-3-Clause`, `Apache-2.0`, `MPL-2.0`, `Zlib`, `Unlicense`, `WTFPL`, `EUPL-1.2`, `GPL-2.0-only`, `GPL-2.0-or-later`,
`GPL-3.0-only`, `GPL-3.0-or-later`, `LGPL-2.1-only`, `LGPL-2.1-or-later`, `LGPL-3.0-only`, `LGPL-3.0-or-later`,
`AGPL-3.0-only` and `AGPL-3.0-or-later`. All of them let people use and change the theme.

What is checked:

- **It has to load in the app.** `python3 tools/gen_site.py` reads every file in `themes/community/` with the app's rules
  (syntax, color tokens, color expressions, component names, the metadata above) and stops with `file:line:column` at
  the first problem, so a broken file fails the site build. `node tools/theme_builder_test.js` then loads each theme
  with the site's copy of the app's theme loader (`docs/assets/site/theme-builder-core.js`), in both modes and with
  every option. CI runs both on every pull request. You can run the same check before sending:
  `python3 tools/gen_site.py --check-community` (on Windows, `py tools/gen_site.py --check-community`). To see it
  in the app, put the file in your themes folder (the table at the top of this page), quit larperCord if it's
  running, and start it with `--theme neon-dusk`.
- **A name of its own.** Not the name of a built-in theme (a file called `orbital.kdl` would take its place in the app)
  and not one already in the gallery. A built-in theme with only the name changed is turned away: change its colors or
  its layout.
- **No copyrighted logos or fonts.** Only `.kdl` files go in the folder, so no images or font files. Don't redraw
  someone else's logo or wordmark with `label`, `shape` or ASCII art, and only name fonts people can get freely.
  Fonts are looked up on the user's system and never ship with the theme. On Linux that goes by family, through
  fontconfig. On Windows it goes by a file in `C:\Windows\Fonts` named after the family, or else Segoe UI, Consolas
  or Georgia ([Fonts on Windows](#fonts-on-windows)), so check that your theme still looks right with those.
- **An open license** from the list above. It tells people they may use and change the theme. If the colors came from
  someone else's theme (the builder's **Open** → "Colors from a Discord theme", for example), that theme's license has to allow
  it, and the description should credit its author.

## Design tips

What separates a good-looking theme from a strange one is almost never the accent color. It's usually:

- **A single concept.** "Notebook", "terminal", "1989 laptop"… and everything follows it: colors,
  font, corners and borders.
- **Surfaces that separate.** Background, panels and elevated elements need clear steps of
  lightness. Purple on purple on purple turns into one blob.
- **Few bright colors.** One accent and, at most, one secondary. Use `roles` with colors from the
  same family so the names don't become a rainbow.
- **One text font**, and at most one for headings (`header … font="Liberation Serif"`).
- **Enough contrast** for `text`, `muted` and `faint` against each panel's background. Use `c-…`
  when part of the layout has a very different background (a dark sidebar in a light theme).
