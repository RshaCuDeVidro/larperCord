# Voice calls

larperCord joins real Discord voice channels and calls in DMs and groups, with end-to-end encryption. Everything voice-related runs on its own thread, created only when you join a call. Outside a call, the module uses no CPU and the app doesn't initialize audio, unless you open Settings → Voice, which reads the microphone for its level meter while it's open.

## Using it

Click a voice channel to join. The panel above your user shows the call, with mute, deafen and disconnect. You can also leave through "Leave call" when you right-click the voice channel. Whoever is talking gets a ring around their avatar. If someone moves you to another voice channel, larperCord follows you there.

Voice channels with a call show how long it has been going, like Discord (`16:42:14`). Settings → Appearance → **Voice channels** picks the format or turns it off, and you can write your own with `{H}`, `{mm}`, `{ss}` and the other fields. The app only wakes up for it while a timer is on screen, and only when the text changes: once a second with seconds, at most once a minute without.

In a DM or group DM, the phone button in the header starts a call; terminal themes show `[call]`. The header shows who's in the call and who's still being rung. An incoming call shows a card with **Accept** and **Decline** and rings until you answer, with a system notification and a taskbar flash, even with the app in the tray. In Do Not Disturb, or in a muted conversation, the card comes without the ringtone. Ringing stops when you answer on another device or the caller hangs up.

Right-click the microphone or headphone button, or the small arrow that shows on hover, to switch the device and its volume, mid-call too; during a call, right-clicking the voice panel shows both. `Ctrl+Shift+M` mutes, `Ctrl+Shift+D` deafens, and `Ctrl+Shift+F` toggles **Fake Deafen** (appear deafened or muted to others while still hearing and speaking; also on the ghost button in the voice bar — right-click for Fake Mute — and in the audio device menu, toggleable in Settings → Voice or Settings → Features). All three keys can be changed in [Settings → Keybinds](page:shortcuts#changing-a-shortcut).

## The call screen

Clicking a voice channel opens the call in the chat area: one tile per person, with their picture and name (in a server, the ones they set for it), a green ring while they talk, their mic and sound when they're off, what they're playing, and a **LIVE** badge when they're streaming, with **Watch Stream** below it. Click a tile for that person's menu (a camera tile: click to focus it, right-click for the menu). Your mic, sound, camera, screen sharing, mixer and leave buttons sit in a bar with the call time, where the message box was. Hover your own tile to see your mic level with the voice detection threshold mark; only then does that meter cost anything.

![The call screen in a server voice channel](shot:f-call)

`Esc`, **Back to chat**, switching tabs or opening a text channel take you back to the conversation, and clicking the call status on the voice panel opens the call screen again. DM and group calls get the same grid above the conversation. Terminal themes show it as text.

Alone in a call, your tile gets smaller, and below it the mascot naps next to "Just you here" and an **Invite people** button.

![Alone in a call](shot:f-call-sozinho)

The tiles follow the theme: its colors, corners and card style (glass in `vidro`, paper in `papel`, a clipping in `editorial`…), with a touch of each person's photo color, and the text switches color when it would be hard to read. Theme authors pick this with `call-style` and `call-tint` on the `messages` component; see [The call screen](page:themes#the-call-screen) in the theme guide.

## Cameras and streams

When someone turns on their camera, their tile shows the video instead of the picture, fitted without stretching, with their name over it. Click it to put that camera in focus in place of the grid (**Back to grid** or `Esc` returns), and use the corner button for fullscreen. Someone who is **LIVE** (Go Live) gets **Watch Stream** on their tile; their LIVE badge under the voice channel and their right-click menu do the same. The stream takes the place of the grid, with how many are watching, its own volume, fullscreen and **Stop Watching**. It says so while it connects, when the streamer pauses and when it ends, with Discord's reason. Leaving the call stops it.

Video needs FFmpeg, the same one in-chat videos use (Settings → Chat → Videos); without it, the tile says so. H.264, VP8 and AV1 are decoded on a thread of their own for each video, at the size they're drawn. Only what's on screen is decoded: a tile scrolled away, another conversation, a minimized window or the tray pause it, and Discord is told to stop sending video while none is visible. With nobody's camera on, nothing runs.

Settings → Voice → **Video** has **Show other people's cameras** (off, Discord stops sending video; turning it on during a call reconnects the call once), **Hardware decoding** (VA-API on Linux, D3D11VA or DXVA2 on Windows, for H.264 and VP8 above 720p; opening the card loads its driver, which costs memory, so smaller videos stay on the CPU; with NVIDIA's VA-API driver on Linux, which loads CUDA for good, only a video shown large, like the stream in place of the grid or fullscreen, goes to the card) and the volume of streams. In the demo, duda has her camera on and Kaká is streaming, with test patterns that go through the same path as a real call.

### Your camera

The camera button on the call bar, next to the headset (`[camera]` in terminal themes), turns your camera on and off. It never turns on by itself, and it turns off when you leave the call. Your tile shows your camera mirrored, like Discord; the others see it the right way. When it can't turn on, the button is greyed out and its tooltip says why (the call is still connecting, there's no FFmpeg, the voice server gave this call no video slot); when the camera or the encoder fails, it turns red with the reason.

Capture is V4L2 on Linux (MJPEG, YUYV or NV12, in the mode closest to what you chose) and Media Foundation on Windows. It's encoded in whatever codec Discord picked for the call: H.264 on the graphics card with larperCord's own encoders (NVENC on NVIDIA, on Linux and Windows; VA-API on Intel and AMD on Linux; Media Foundation on Windows), otherwise libopenh264 or libx264 on the CPU through FFmpeg, or VP8 with libvpx. Each frame gets DAVE end-to-end encryption before it's split into packets. Missing packets are resent on request, a keyframe goes out when someone asks for one, and the bitrate drops when the network loses packets and comes back up when it clears. With the camera off, nothing runs: no thread, no device open.

Settings → Voice → **Your camera** has which camera (the list is only looked for when you open it), **480p** or **720p**, **15** or **30** frames per second, **Hardware encoding** and **Preview**, which opens the camera only when you click it. In the demo, a test-pattern camera goes through the real encoder, packetizer, reassembly and decoder, and that's what your tile shows.

### Sharing your screen

The **Share Your Screen** button on the call bar, next to the camera (`[screen]` in terminal themes), opens a small panel. **What to share**: on Linux the system's own picker asks which screen or window when you go live, and it can remember the choice for next time (**Ask again next time** forgets it); on Windows the panel lists your screens and windows. **Quality**: the resolution (**Auto**, 720p, 1080p, 1440p or **Source**, your screen or window's own size up to 4K) and 15, 30 or 60 fps, on any account. Auto is 1080p when your graphics card's H.264 encoder opens and 720p otherwise; above 1080p 30 without the graphics card, a note warns that the CPU may not keep up and other people's voices can crackle. **Encode with**: **Automatic** (the graphics card, and the CPU if it doesn't open), **GPU** only or **CPU** only. **Automatic quality** drops 60 fps to 30 and then the resolution one step at a time when your computer can't keep up, keeps a step only if it helped, and goes back up with headroom. **Show cursor** draws your mouse cursor in the picture (on Linux, when the portal lets it be hidden). **Share sound** sends sound with the screen: on Windows a shared window sends only its app's sound and a whole screen everything except larperCord (on Windows older than build 20348, all sound, the call included), and a line under the switch says which; on Linux, **Sound from** picks **All sound** or one of the apps playing right now. Settings → Features → **One app's sound when streaming** turns that off: then a window on Windows sends everything except larperCord, like a whole screen, and Linux sends all sound. Then **Go Live**. On Windows a whole screen is captured with DXGI duplication (no yellow border on any Windows) and a window with Windows Graphics Capture (no border on Windows 11); with an NVIDIA card the screen goes from the capture to NVENC without passing through the CPU, and with Intel or AMD through the Direct3D 11 video processor to Media Foundation. The stream is only created after you pick the screen, so cancelling the picker creates nothing.

While live, the panel says **You're live** with how many are watching, the quality going out and the encoder in use, **Pause**/**Resume** and **Stop Streaming**, and your stream takes the place of the grid so you can see what you're sharing (**Back to grid** returns; your tile's **Your Stream** brings it back). It never starts by itself and stops when you leave the call. When Discord ends it (full, not allowed, rate limited) or the system stops the capture (its own stop button, the window closing), it says why. With **Share sound** on, a line under the summary says what is going out (**Sound of** the app, **All sound except larperCord** or **All sound, the call included**); on Linux, when the chosen app stops playing or closes its sound, the line says so, and its sound comes back when it plays again. When the sound doesn't open, or stops and can't come back, that line says why instead, with the system's step and its error code. Off, nothing runs: no thread, no portal, no capture.

Capture on Linux is the ScreenCast portal (the cursor drawn into the picture when the portal allows) with PipeWire, loaded at runtime, in shared memory; there's no DMA-BUF path yet, and on a bare X11 session without the portal it can't capture. On Windows it's DXGI Desktop Duplication for screens (with GDI as a fallback) and Windows Graphics Capture for windows (with PrintWindow as a fallback), with the cursor drawn in; the capture comes back after a fullscreen game, the lock screen or a driver reset, and a shared window that closes is followed to the program's new one. Each frame goes to the encoder as it came when the graphics card encodes at the same size, is shrunk on the NVIDIA card when the quality is smaller, or is scaled to the quality as I420 for the CPU; it's encoded like your camera, tuned for screens (a keyframe every 3 seconds, sharper text); a still screen resends its last frame every second. A watchdog reopens the encoder (and, if it happens again, leaves the graphics card capture) when frames keep coming but none is encoded for 2 seconds. **Share sound** on Linux is the monitor of your default output, which includes the call (leave it off if the call would echo back to the people watching), or, with an app picked, a capture that the session manager doesn't connect to anything: larperCord connects each output port of that app's streams (matched by `application.name` or the executable) to it as they appear, so the app still plays on your speakers and no other sound goes in. If that capture can't open, the panel says why, and all sound is never sent in its place. On Windows it's WASAPI loopback on a thread of its own that waits for Windows' audio events. From build 20348 on it's per-process loopback: a shared window sends its app's process tree (for a Store app, the process inside the ApplicationFrameHost frame), and a whole screen, or a window whose app capture fails, sends everything except larperCord's own process tree. On older builds, or when that fails at any step, the whole default output goes, call included. When the default output changes mid-stream (a Bluetooth headset connects, you pick another device), the sound capture reopens on the new one, at most every 2 seconds, and gives up after 3 failures in a row.

In the demo, **Go Live** shares a test screen and a quiet tone through the real encoder, packetizer, reassembly and decoder, and that's what your stream view shows.

## Volume per person

The **mixer** gives each person their own volume, plus two switches that are off by default and only touch that person:

- **Remove noise** runs the same noise suppression as your microphone (RNNoise) on their sound. It uses a little CPU while they talk, which is why it's per person, and it only exists while the switch is on.
- **Even out volume** raises a quiet voice and lowers a loud one toward everyone else's level, without lifting the background hiss in their pauses. It stays between a quarter and four times the original volume.

Your choices are saved and apply to every call.

![The call mixer, with Remove noise and Even out volume for each person](shot:f-voz)

Right-click someone in your call, wherever they appear (the voice channel, the member list, a message, a DM call), for **User Volume**, from 0 to 200% (100% is normal), and **Mute for Me**. It's the same setting as the mixer, so the two stay in sync. Muting keeps their volume, so unmuting brings back the same level.

## The voice panel

The voice panel shows your ping, the connection quality by color and when you're transmitting, and it warns you if the microphone doesn't open or if the server muted or deafened you. Other people's mute and deafen show in the call list.

Channels where you lack the permission to connect are shown with a padlock, and the app doesn't try.

## Settings → Voice

- **Microphone and output**: remembered by name, back to the default if they disappear, and you can switch in the middle of a call.
- **Volumes, a live microphone level** and **Test microphone**, which plays back what you say, with the filters on. Use headphones.
- **Voice activity**: an adjustable threshold on the meter, or **Automatic sensitivity**, which learns your background noise.
- **Push to talk**: a key or mouse button. Sending continues for a moment after you release, so the last word isn't cut. On Linux it only works while the window is focused. On Windows it also works while another window is focused, like a game, and that app still gets the key: the app reads it without a keyboard hook. That covers most keys (letters, `F13` to `F24`, the side mouse buttons…), and the page says when the one you picked only works with the window focused.
- **Filters**: a high-pass that removes rumble below 90 Hz and a noise gate. Each one can be turned off.
- **Noise suppression**: Off or RNNoise, on by default and switchable mid-call. It runs on your computer, delays your mic by 20 ms and costs about 2% to 3.5% of a core on a 2011 Core i5 while the mic is open, and less on newer processors. Off, muted or with the push-to-talk key released, it costs nothing.
- **Echo cancellation**: on by default and switchable mid-call. In a call it removes from your mic what the call plays on your speakers, so people on speakers don't send the call back. It takes a couple of seconds of the others talking to learn the room, adds 10 ms to your mic, and costs about 2% of a core on a 2011 Core i5 during a call. Off or outside a call it costs nothing; with headphones it makes no difference. Settings → Features has the same switch.
- **Talk time**: counts how long each person talks in the call, you included, from the green speaking ring, and shows it with bars when you leave and from the bars button on the call bar during the call. In memory only; turn it off here.
- **Sounds**: one row per event (you join or leave, someone joins or leaves your call, mute, unmute, deafen, undeafen and the ringtone). Each can be Off, Soft, Classic, Marimba, Crystal, Retro, 8-bit or your own WAV or Ogg Opus file (up to 2 MB and 5 s, 15 s for the ringtone), with a preview and a volume. All of them are made by the app itself (synthesized, no audio files from anywhere). **Call sounds** still turns all the short ones on or off. Settings → Notifications switches every sound to a pack in one click (Soft, the default, Classic or 8-bit) and exports or imports the whole set as one .zip.

![The voice settings page](shot:f-vozcfg)

## Soundboard

The four-pad button on the voice bar (`[sounds]` in the terminal theme) opens the **soundboard**: a grid with your own sounds. Click one and, in a call, it goes into your microphone, mixed after the noise suppression and the filters so they don't eat it. Playing a sound counts as transmitting: it goes out even with voice activity idle or the push-to-talk key up, and your ring lights up while it plays. Muted, deafened or muted by the server, nothing goes out and the grid says so. Outside a call, only you hear it.

- **Add sound…** (or dropping an audio file onto the panel; a file dropped anywhere else goes where it would without the panel) takes a WAV, MP3 or Ogg Opus file of up to 10 MB and 60 s (up to 120 sounds). It's copied into the `mesa` folder in the settings folder (`~/.config/larpercord/mesa/` on Linux, `%APPDATA%\larpercord\mesa\` on Windows) and the list goes into `settings.kdl`, so it's the same for every account.
- Right-click any tile in the grid to preview it only for you, turn **Loop** on or off, pin it to favorites, remove it, or open **Edit sound…** to change its name, volume (0 to 200%), shortcut (Ctrl, Alt or an F key; not the ones that edit text, like Ctrl+C or Ctrl+V, nor Ctrl+Alt with a letter, which is AltGr on many keyboards), loop, color, emoji, category, and start/end **trim**. You can also search your sounds, filter by **Favorites** or custom categories, drag tiles to reorder them, and click the stop icon on a playing tile to stop only that sound.
- The speed button next to the speaker ("1x") opens **Pitch / Speed** (50%–200%), which changes the sounds already playing too. A sound with **Loop** plays again until you stop it: its loop icon lights on the tile and on the voice bar button, and its own shortcut stops it; asking for it again restarts it instead of stacking another copy. **Hear it too** also plays the sound in your headphones during a call. **Overlap** lets a new sound play along with the one already playing (up to 8); off, it cuts the previous one. **Stop all** stops everything; it's also in the **Find sounds** tab, a right-click on the voice bar button does the same, and Settings → Keybinds has **Stop the soundboard's sounds** (no shortcut by default).
- The speaker button next to the panel's tabs opens two volumes, also in Settings → Voice → Soundboard: **Call** is the sounds going into your microphone (what the others hear) and **For you** is what you hear (**Hear it too**, sounds outside a call and the Find sounds previews). Each sound keeps its own volume on top of these.
- Each sound in the grid shows its length at the current speed (for sounds added before 0.8.0, after it plays once) and its shortcut; while it plays, how much has played. In Settings → Voice, the play button of a playing sound turns into stop.
- For a shortcut that works with another window focused, bind `larpercord ctl sound-play <name>` in your desktop (see [`larpercord ctl`](https://github.com/RshaCuDeVidro/larperCord/blob/main/docs/ctl.md)).
- Files are decoded before they play, only the trimmed part, on a thread of their own: neither the thread that plays for you nor the call's thread decodes, they only add the samples. With nothing playing, the soundboard costs nothing.
- Settings → Features → Soundboard hides the button and turns the shortcuts off.
- **Find sounds**, the panel's second tab, browses MyInstants (trending in a region you pick; Brazil by default with the app in Portuguese, otherwise the United States) or SoundButtonsWorld, by category or search, with **Load more**. Click a sound's colored button to hear a preview only you hear (never in the call); it spins while it loads, and if it can't play it turns red with the reason in its tooltip (click it again to retry); while in a call, the microphone button plays a sound directly into the call without saving it; **+** downloads it into the `mesa` folder with the site's name (showing a ✓ if it's already in your library, by the sound's address on the site), within the same 10 MB and 60 s. A sound sent into the call that arrives after you left it doesn't play. Nothing goes to those sites until you open the tab, and closing it cancels what's loading.

## Stage channels

A stage channel has its own icon in the channel list and, while it's live, a red **LIVE** tag with the stage topic under its name. Joining works like any voice channel, but you start in the audience: the call screen splits into **Speakers**, with the usual tiles, and **Audience**, with smaller pictures, a ✋ on raised hands and a 🎙️ on people who were invited to speak.

- The call bar shows what you can do where you are: **Request to Speak** (it needs the server's Request to Speak permission) and **Lower Hand** in the audience, **Accept invite to speak** or **Decline** when a moderator invites you, and **Move to Audience** while you speak. With Mute Members you can **Speak** right away.
- Moderators (Manage Channels, Mute Members and Move Members on the stage) get **Start Stage…** on the call bar and in the channel menu: a topic of up to 120 characters and, with Mention Everyone, a notification to @everyone. While it's live, the same place changes the topic or ends the stage.
- In a member's menu, someone with Mute Members gets **Invite to Speak** (for someone in the audience) or **Move to Audience** (for a speaker).
- Nothing changes in the voice connection itself: while you're in the audience, the app doesn't transmit, like when the server mutes you.

## Discord's soundboard

Apart from your own soundboard, the waveform button on the call bar (`[sounds]` in the terminal theme) opens **Discord's soundboard**: Discord's default sounds, the server's sounds and, with Nitro, the sounds of your other servers. Without Nitro those show a lock, and if you try, Discord's own answer says why. There's a search box at the top.

- A click asks Discord to play the sound. Discord then tells everyone in the call, you included, and each person's app plays it.
- Here, the sound is downloaded once from Discord's CDN and kept in the cache (`~/.cache/larpercord/soundboard/` on Linux), then played through the call output, mixed with the call. It never goes into your microphone.
- Deafened, nothing plays, and what was playing stops. **Settings → Voice → Discord soundboard** turns the sounds off or sets their volume (0–100%), on top of each sound's own volume.
- Discord refuses to play sounds while you're muted or deafened by the server, deafened, or in a stage's audience; the picker says so before you click.

## Reactions in the call

The smiley button on the call bar opens a row of quick emoji. A reaction, from anyone in the call, floats up over that person's tile on the call screen and next to their name under the voice channel for about 2.4 seconds. It only redraws while a reaction is alive, and with **Reduce motion** reactions don't show. Discord accepts them under the same rules as the soundboard.

## Voice channel status

The line Discord shows under a voice channel's name (what's going on in there) shows in the channel list, kept up to date while you're connected. With the Set Voice Channel Status permission, **Set Channel Status…** in the channel menu or the pencil on the call screen changes it (up to 500 characters) or clears it. Outside the call, Discord also asks for Manage Channels.

## How it works

| Layer | What it uses |
|---|---|
| Signaling | Voice gateway v8 over WebSocket, with heartbeat (`seq_ack`) and RESUME when the connection drops |
| Connection | IP discovery (74-byte packet) and Select Protocol over UDP |
| Transport encryption | RTP with `aead_xchacha20_poly1305_rtpsize` |
| End-to-end encryption | DAVE over MLS, through libdave and MLSpp |
| Codec | Opus at 48 kHz stereo, 20 ms per packet. Lost packets become Opus packet-loss concealment |
| Video | IDENTIFY says `video` and asks for one camera layer (RID `100`), whose SSRC and RTX SSRC come in READY; op 12 announces our audio and, with the camera on, that layer (size, frame rate, bitrate), withdrawn when it stops. FFmpeg loads on its own thread when the first camera shows up on screen or ours turns on, and op 14 (Session Update) offers the codecs it decodes and encodes (Select Protocol does, when it was already loaded); payload types follow the numbering every client uses (H.264 101/102, VP8 105/106, AV1 107/108 with RTX; H.265 103/104 is reserved and never offered); the codec we send is the `video_codec` of op 4 or op 14. Op 15 names each known video SSRC, 100 for the ones on screen and 0 for cameras nobody is looking at, with `any` 100 for everything else (never `"any":0`, which would cut the sound too), and an op 15 asking for none of ours pauses it. Receiving: each person's video SSRCs (and RTX) come from their op 12; a packet with a payload type nobody announced on one of those SSRCs uses the session codec from op 4/op 14; packets are reassembled into frames (H.264 single NAL, STAP-A, FU-A; VP8; AV1 aggregation and OBUs) with a short reorder wait; a loss drops the frame and sends an RTCP PLI for a keyframe; DAVE comes off each whole frame, then libavcodec decodes it. Sending: the H.264 SPS is adjusted so WebRTC won't rewrite it, DAVE goes on each frame with its codec, the frame is packetized (single NAL, STAP-A, FU-A; VP8 descriptor with a 15-bit PictureID) with header extensions 5 (transport sequence), 7 (content type, screen) on Go Live only and 11/12 (RID), and no playout delay, paced at 2.5 times the bitrate; NACK resends from a history over RTX, PLI and FIR ask for a keyframe, REMB, receiver reports and transport-cc move the bitrate, and a sender report goes out every second; op 12 goes out again when someone joins (op 11), after a DAVE key change and when the size changes |
| Go Live | Watch Stream (gateway op 20) with the stream key, then STREAM_CREATE and STREAM_SERVER_UPDATE open a second voice connection on the stream's server (its `rtc_server_id` as `server_id`, the same session ID) with its own DAVE group. It offers only decoding, H.264 first and VP8, and its op 15 always asks for the streamer's video SSRCs by name at 100; op 14 there updates the session codec. Op 19 stops |
| Go Live (yours) | Create Stream (gateway op 18: `type` guild or call, `guild_id`, `channel_id`, `preferred_region` null) once the capture has a screen; STREAM_CREATE and STREAM_SERVER_UPDATE for our own key (`guild:{g}:{c}:{me}` or `call:{c}:{me}`) open a voice connection on the stream's server that sends: IDENTIFY offers a `screen` layer (READY reports it as `video`), Select Protocol offers only H.264 (encode and decode), op 12 announces it with the first frame (again when a viewer joins, after a key change, when the size changes and when it resumes), keyframes come every 3 s with the SPS and PPS in each (the last ones are added when an encoder leaves them out), and frames take the camera's sending path (DAVE with the stream's group, packetization, pacing, NACK/RTX, PLI/FIR). Shared sound is Opus at 128 kbps on the stream's audio SSRC, announced with op 5 `speaking` 2 (SOUNDSHARE) and carrying RTP header extension 9 with the SOUNDSHARE bit. Op 22 with `paused` false follows op 18 right away (viewers of a paused stream get no picture) and again when STREAM_CREATE/STREAM_UPDATE says paused without you pausing; op 22 pauses and resumes, op 19 stops; `self_stream` is set by Discord, and STREAM_UPDATE/STREAM_DELETE bring the viewers, the paused state and the reason |
| Audio | SDL3 mixes. Each person is one `SDL_AudioStream` on the same output device, and their volume is the stream's gain. The microphone is a stream read every 20 ms |
| Your microphone | Every 20 ms: input volume, the 90 Hz high-pass, echo cancellation, noise suppression, the level the meter shows and the noise gate, in that order. Echo cancellation is SpeexDSP's (`mdf.c`, a 200 ms filter in 10 ms blocks, plus its residual echo suppressor with the noise suppression at 0 dB); its reference is the output device's mix, copied by SDL's post-mix callback into a lock-free ring and read one frame per microphone frame, with a 5 ms margin kept stable (too much lag for a whole second shortens it; the output stalling waits for two frames again) |
| Per person, when switched on | **Remove noise** passes their sound through RNNoise every 20 ms; turning it off fades back to the raw sound over a few frames. **Even out volume** measures speech only (silence and hiss don't count), goes down fast and up slowly, ramps within each frame and has a peak limiter |

A few details that took work to get right:

- The "speaking" opcode (op 5) goes out once when the session opens, and again on resume. It doesn't toggle on every sentence, since the server dropped the start of each one that way.
- The RTP clock keeps moving with real time while you're silent, so receivers don't drop your packets after a pause.
- Jitter margin applies only at the start of each talk spurt and inside a speaker's own pauses. Applying it whenever the queue emptied caused audible gaps.
- The RTP clock tells a speaker's pause from a late packet: the sequence number only moves with a packet, the clock always moves. A noise gate closing isn't a bad network.
- When a queue is about to run dry, Opus concealment fills in and fades to zero, so a stall never cuts mid-wave. Audio that doesn't continue from where it stopped starts from the last value played.
- `zig build voz-rede` runs real Opus through simulated bad networks and compares the playback logic, counting gaps and clicks. `LARPER_VOZ_FALA` picks a speech file and `LARPER_VOZ_WAV` saves the output to listen to.
- People already in a call can arrive before DAVE exists, so they're kept and added when it starts.

## Limits today

- On Linux, push-to-talk only works while the window is focused, because SDL has no portable global shortcut. On Windows it works from any window.
- Noise suppression targets steady noise. Typing and bangs may get through, and other voices stay.
- Echo cancellation is tested with synthetic signals (an echo path and a voice), not with a real room yet. It can't help with Bluetooth speakers whose delay goes past 200 ms, and when you and the others talk at the same time it may lower your voice for a moment.
- Screen sharing on Linux needs the ScreenCast portal and PipeWire (no DMA-BUF path yet, no capture on bare X11 without the portal), and its shared sound includes the call. On Linux, a screen bigger than the quality is shrunk on the NVIDIA card (or on the CPU with Intel and AMD) after PipeWire hands it over in shared memory.
- Video was tested with synthetic streams (test patterns, and your camera's and screen's own paths looped back in the demo), not yet against the real Discord, a real camera, a real portal or a real Windows capture.
- No automated test for a real call. QA covers the UI and the settings, with a fake audio device.

## Debugging

On Linux, start it from a terminal (quit it first if it's open in the tray) with:

```bash
LARPER_VOICE_DEBUG=1 larpercord
```

On Windows, or without a terminal, turn on Settings → Advanced → **Save debug log** before joining the call, then use **Open the log folder**. The file is `%LOCALAPPDATA%\larpercord\debug.log` on Windows and `~/.cache/larpercord/debug.log` on Linux.

Either way you get opcodes, close codes and DAVE events, and microphone level and frames sent. While you share your screen with sound, it also says which capture opened (or which step refused it, with its error code) and, every 5 seconds, follows the shared sound from the system to the packet: how much came in, how much was dropped, and how many packets went out or why they didn't. It never contains the token or any keys.

To test only the connection, `--voice-test` joins a channel for 25 seconds, **always muted**:

```bash
LARPER_TOKEN=... larpercord --voice-test GUILD_ID CHANNEL_ID
```

On Windows it only takes the token from `LARPER_TOKEN`, and its text has to go to a file, since there's no console:

```powershell
$env:LARPER_TOKEN = [Net.NetworkCredential]::new('', (Read-Host 'Token' -AsSecureString)).Password
Start-Process "$env:LOCALAPPDATA\Programs\larperCord\larpercord.exe" -ArgumentList '--voice-test','GUILD_ID','CHANNEL_ID' -NoNewWindow -Wait -RedirectStandardError voice.txt; Get-Content voice.txt
Remove-Item Env:LARPER_TOKEN
```

The protocol follows Discord's voice documentation and the [DAVE protocol documentation](https://daveprotocol.com).
