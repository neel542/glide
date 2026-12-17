# Glide

A Mac assistant you talk or type to. Press Alt+7 (Option+7 on a Mac keyboard) in any app, then say what you want, or type it and press Return. Glide reads the screen as text, then clicks and types for you, and writes its answer on screen.

Simple requests run on a model on your own Mac, so nothing leaves it and nothing is billed. Hard requests can go to Claude: through a Claude Code plugin on your own Claude plan, or on your own Claude API key if you give Glide one.

"Glide" is a working name. This is an early build: read "What has and has not been tested" before relying on it.

## What you need

- An Apple Silicon Mac on macOS 14 or later.
- Apple's Command Line Tools: `xcode-select --install`.
- For the local brain: [LM Studio](https://lmstudio.ai) running with a planner model loaded. For clicking by sight, also load `Holo-3.1-0.8B` (8-bit MLX build).
- For the Claude brain: Claude Code, signed in with your own plan, or a Claude API key (see "Use your own Claude API key").

You need at least one brain. Both is best.

## How much memory and disk

Measured on a Mac Studio (M5 Max, 64 GB) on 16 December 2026.

| Setup | Planner | Memory | Disk | Everyday tasks planned right | Suits |
|---|---|---|---|---|---|
| Full | Qwen4 35B, 4-bit | about 37.5 GB (36.1 planner, 1.0 sight model, up to 0.6 app with speech) | planner file plus about 2.3 GB | 45 of 48, median 0.6 s a plan | 48 GB and 64 GB Macs |
| Light | Holo-3.1-4B, 8-bit | about 6.5 GB (5.2 planner, 1.0 sight model, app) | about 6.5 GB | 33 of 48, median 0.44 s a plan | 16 GB Macs. It plans worse and is easier to steer, so use it with Brain on Auto and the safety switches on |
| Claude only | none on the Mac | 0.15 to 0.6 GB | about 1.3 GB (speech models) | not measured | any Apple Silicon Mac. Every request uses your Claude plan |

Pick the planner in the menu under Local model. Pick the brain under Brain.

Best hearing adds 4.1 GB on disk. The app itself stays at 0.2 to 0.6 GB; the model's file is mapped on top of that (4.3 GB shown as resident), which the system can take back when memory is short.

## Install

```bash
./build.sh install
```

```bash
open ~/Applications/Glide.app
```

A small ring appears in the menu bar. Open its menu and click each permission line that says it is off:

- **Accessibility** (required): lets Glide read buttons and fields, click and type.
- **Microphone**: for speaking to it. Speech is turned into text on the Mac.
- **Screen Recording** (optional): only for clicking things that have no readable label.

Then choose your planner under Local model.

macOS ties the Accessibility switch to the app's signature. Without a signing certificate every rebuild looks like a new app and the switch has to be turned on again. To stop that, make a certificate once: Keychain Access, Certificate Assistant, Create a Certificate, name `Glide Dev`, type Code Signing. `build.sh` uses it when it is there.

## Using it

- **Press Alt+7 (Option+7) in any app.** Glide starts listening and a bar opens for typing. Say what you want and stop talking: it does it, then keeps listening for the next thing. Or type the request and press Return. Escape closes the bar. Press the shortcut again to stop listening. The same box is at the top of Glide's window, and the menu bar icon has Talk to Glide and Type a request.
- **While it listens** the menu bar icon is filled in and a small "Listening" pill stays at the top of the screen. Things said while a task runs wait their turn; "stop" ends the task and drops what was waiting. Three minutes with nothing said ends the session. With a Bluetooth headset the open microphone keeps it in call mode (music sounds worse) until you stop listening.
- **It follows you as you speak.** Your words show in the bar, or in the pill, about every second while you are still talking. A first sentence that needs no thought ("Open Chrome.", "Go to github.com.") starts at once, while you say the rest. Anything longer is understood whole, once you stop: cut into sentences, "his channel" or "the second one" would lose what they point at.
- **The shortcut is two keys on purpose.** The system holds it for Glide, so either Alt key works, no permission is needed, and the keys never reach the app in front. Change it in Settings, Shortcut: Alt+7, Alt+Space or Control+Space.
- **Or say its name.** Settings, Listen for the name, then "Jarvis, open Chrome". The name is yours to change. While it waits the microphone is open, which puts a Bluetooth headset in its call mode (music sounds worse), so it is off unless you turn it on.
- **Answers are written on screen, large,** in the pill at the top, with your request small above them. What Glide is doing stays small. Speak replies is a switch, off by default. When Glide points at something or works on something that lies under the pill, the pill moves to the bottom of the screen until the task is over, so the thing shown is never under the words about it.
- **You can say how it is written**, while an answer is showing: "write that in red", "make it way bigger", "get rid of that". These change Glide's own writing at once, with no model asked. Settings, Overlay, Size sets how large everything is drawn (Large to start with).
- **One button sits at the right end of the pill.** While a task of Glide's own runs it is a stop button: one click ends the task, and an answer still on its way is dropped. While Glide is listening and resting it is a microphone: click it to mute. Muted, it turns red, the microphone is closed, nothing heard is acted on and the session stays; click again to listen. It is the only part of the overlay that takes a click. Pressing Escape twice quickly stops a task from any app.
- **What you say in a session is taken as said to it.** Only when something else may be talking (another app is using the microphone, such as a call or a dictation tool, or sound is playing through speakers) does the planner decide whether each thing heard was for Glide. What it leaves alone shows one line, "Heard, but not taken as said to me", so you know why nothing happened. Say the name ("Jarvis, ...") and it is always for Glide. Settings, Ignore talk that is not for (its name), turns the deciding off.
- **Two speech models hear you.** A quick one writes the live words and finds the pauses. A stronger one writes each finished thing you said, as clean text with no "um" and no false starts. With Best hearing on (Settings, Voice, or the menu; on by default on a Mac with 32 GB or more) that is Cohere Transcribe 2.0 at full size: 4.1 GB, fetched once, and about half as many words wrong from a headset microphone. It needs 0.8 s a reading, so it starts a quarter second into your pause and is usually done before the pause is. With Best hearing off it is the Nano (about 590 MB, 0.2 s). A faint recording is brought up to a normal level first. If both do not hear about the same amount, the quick one's words are used, so a sentence is never made up over noise. A name it still gets wrong is matched to the apps on your Mac ("Chargib T" is read as ChatGPT).
- **Answer its question by voice.** When Glide asks before a risky step, say "yes" or "send it", or "no" or "don't". "No, go back instead" is taken as the no and as your next request. A request that is only the order ("Send it.") is the yes already, so it is not asked back.
- **"Mute yourself"** closes the microphone, as the button does. Muted, the pill says how to come back: click the red microphone, press the shortcut (muted, it unmutes and the session goes on), or choose Unmute the microphone in the menu.
- **It waits for you to finish.** A request it knows by heart starts after half a second of silence, a finished sentence after 0.9 s, a half-finished one after 1.6 s. "Wait" or "hold on" stops what is running and is answered at once, with no model asked.
- **Tabs by name.** "Go to the WhatsApp tab" or "back to Claude" switches to the tab that is already open and opens nothing, also when the name was heard a little wrong. "Close the Wikipedia tabs" closes those tabs one by one, each by its own close button; the window is closed only when you say window.
- **Dictate a message.** "Type: ..." puts your words in the box whole, without answering a question that is in them and without sending. Glide remembers what it typed for ten minutes, so "send the message" or "write it again here" needs no repeat.
- **Steer by single words**: "left", "down", "press enter", "scroll down" press that key at once, so a game or a list can be driven by voice. "Hang up" or "that's all" ends the listening session.
- **"Circle the ..." and "show me where ... is"** draw a ring or an arrow on the thing and touch nothing.
- **"This" means what your pointer is on.** Point at a video, a button or a row and say "open this", "press this" or "what is this". With no pointer on anything, "this" is the thing in use: the video that is playing, the row that is selected.
- **Many clicks on one thing are one step**: "click it 50 times", or a click-speed test, goes as one burst of real clicks, about 560 to 590 a second on the test Mac, up to 20,000 in a step. Where a page swaps its start button for a click area the clicking carries on in the same place, and it ends when the test's result comes up. Clicks on different things in one plan go about 40 ms apart.
- **"Remember that ..."** keeps a line for every later plan ("remember that my work browser profile is the second one"). Up to 20 lines, kept in `memory.txt` on this Mac. "Forget everything you remember" empties it.
- **A glow round the screen shows what it is doing**: cyan when the Mac is thinking, violet when Claude is, amber when it waits for your yes, red when it stopped. Glide's own pointer glides to what it clicks and the thing lights up; a field being typed into stays outlined; a finished task ends with a check mark. Confetti is kept for when you ask for it ("and celebrate") or for a task that took more than a minute, so it stays a celebration. With Reduce Motion on in System Settings, things fade instead.
- **A new request replaces the one in hand. "Stop" ends it,** and so does the stop button. Touching the mouse or keyboard stops it too.
- **Follow-ups work**: "open Chrome", then "close it". Glide keeps the last four exchanges for ten minutes, on this Mac only.
- **Activity** (in the window) lists every request: what you asked, what Glide said, each step, how long it took, where it ran and what Claude cost. Clear empties it.
- **Brain**: This Mac first and Claude when needed, This Mac only (nothing leaves it), or Claude only. Claude is reached through Claude Code on your own Claude plan (a switch, see below), a Claude Code session with the plugin, or your API key.
- **Teach a task**: do it once by hand while Glide watches, say its name, and it becomes a recipe. Recipes replay with no model, so they are instant and free.

What it can do in one request: open apps and sites, go to a tab that is already open, open two to six pages as tiles, click, type, paste a table, press shortcuts, scroll, make a window full screen, minimise or close it, hide the other apps, carry facts from one screen to the next, answer a question from the screen or from what the model knows, draw an arrow to something ("show me where the limit is"), and save a screenshot. With Screen Recording on it can also look at a picture of the screen when the app gives it no text (games, drawings, photos).

## How it decides what to do

It tries the cheapest thing first:

1. A recipe that matches your words. No model.
2. A plain request ("open Chrome", "go to github.com", "google air fryers", "full screen", "scroll down", "take a screenshot"). No model.
3. The local planner, given the screen as a list of buttons and fields. It gets up to twenty rounds of plan, act and look again. The same steps on an unchanged screen end the task.
4. A picture of the screen, for the local model only, when the list has nothing to go on (needs Screen Recording).
5. Claude, when the local planner passes the task on or fails twice (Auto), or always (Claude only). A listening Claude Code session gets it first, since your plan already covers it. With none listening, your API key is used, if you gave one. With neither, the local model is told so and carries on itself.

## Connect it to an AI app

Glide's four tools work in any app that speaks MCP. From the menu bar icon, open **Connect to an AI app**:

| Menu item | What it does |
|---|---|
| Claude Code | Adds Glide to every Claude Code session, using Claude Code's own command |
| Codex | Adds three lines to `~/.codex/config.toml`, which the Codex app and its command line share. Quit and reopen Codex afterwards |
| Other apps: copy the setting | Copies the block that Cursor, the Claude desktop app, Gemini CLI and Windsurf take in their MCP settings |
| Claude Code with voice (opens Terminal) | Starts the Claude Code session described in the next section, the only one that receives requests you speak |

The same from a terminal, with `claude`, `codex` or `other`:

```bash
~/Applications/Glide.app/Contents/MacOS/Glide connect codex
```

Then ask that app in plain words, for example "use Glide to open Calculator and work out 17 times 23". Glide's safety switches apply whichever app is asking.

To disconnect, run `claude mcp remove --scope user glide` or `codex mcp remove glide`, or delete the block you pasted.

Only the Claude Code plugin below receives requests you speak to Glide. In every other app you type the request.

## The Claude plugin

With Glide running, choose **Connect to an AI app, Claude Code with voice** in the menu, or start the launcher yourself (`build.sh install` puts a copy beside Glide's settings):

```bash
~/Library/Application\ Support/Glide/plugin/start.sh
```

It starts Claude Code with Glide and nothing else: none of your other connectors, skills or settings. That matters for cost. Measured on the same Calculator task with Sonnet 5.5:

| | Tokens Claude read as new | Tokens re-read from cache | Time |
|---|---|---|---|
| A full setup (30 connectors, 200 skills) | about 110,000 | about 67,000 | 21 s |
| `start.sh` | about 7,100 | about 20,000 | 14 s |

Two more things keep it cheap:

- **Every task starts fresh.** Claude hands each task to a small helper (the `glide-operator` agent) that sees only that task and answers in one line. The main conversation grew by 431 tokens for a whole task, so a long session does not get more expensive as it goes.
- **Claude reads the screen as short text**, only when a task needs it, and gets a few words back from each step.

The session `start.sh` opens has no shell and no file tools, so nothing read from a screen can make it touch your files. The four Glide tools run without a prompt each time. Glide itself still stops and asks before anything risky.

Claude Code will show a warning about development channels the first time: that flag is what lets spoken requests reach Claude. See [plugin/README.md](plugin/README.md) to load the plugin into your usual setup instead.

Claude sees the screen as text, never as video, and only when a task is handed over. Apps marked view-only or blocked are never shown to it.

## Use your own Claude API key

For hard tasks without a Claude Code session open. In the menu: **Claude API key, Add a key**. Paste a key from [platform.claude.com/keys/api-keys](https://platform.claude.com/keys/api-keys) and choose Save.

- **Where the key lives:** in your Mac's Keychain. Never in the settings file, the log or anything Glide sends except the request to Anthropic itself.
- **When it is used:** only when a task needs Claude and no Claude Code session is listening. Never in Local only.
- **What is sent:** your words, the screen as text and the steps already done. Apps marked view-only or blocked are not sent.
- **What it costs:** Anthropic bills your API account for each call. The menu shows today's calls, tokens and an estimate in dollars. Each call stands alone (instructions, the screen now, steps done so far), so Claude never re-reads a growing conversation. A task takes at most 8 calls.
- **Which model:** Claude Opus 5.5 unless you pick Claude Sonnet 5.5 in the same menu, at half the price. `claudeModel` in the settings file takes any other model id.
- **If a safety check at Anthropic declines a request,** Anthropic re-runs it on its own stand-in model inside the same call (its "fallbacks" option, which Glide turns on).
- **Change or remove it** from the same menu. Save with an empty box changes nothing.

Unlike the plugin, this path does not save a recipe after a hard task yet, so the same hard task is paid for each time. If you build Glide yourself without a signing certificate, macOS asks once per rebuild whether Glide may read the key.

## Claude on your own plan, with no key

Settings, Brain, "Claude, on your Claude plan". Glide then asks Claude through the Claude Code command already signed in on this Mac, so it runs on your Claude subscription and needs no API key and no terminal window left open.

- **When it is used:** as the API key is: only when a task needs Claude (Brain on "This Mac first"), or for every plan (Brain on "Claude only"). Requests that need no thinking ("open Chrome") and saved recipes stay instant either way.
- **What is sent:** your words, the screen as text and the steps already done. Apps marked view-only or blocked are not sent. Nothing of Claude Code's own is loaded with a call: no tools, no settings, no saved session.
- **How fast:** measured on this Mac, 3.2 to 3.7 s for one plan with Claude Sonnet 5.5, against 0.5 to 0.7 s with Qwen4 here. About 1.5 s of each call is Claude Code starting up.
- **Which model:** Sonnet. `planModel` in the settings file takes `haiku` or `opus`. Haiku was not faster here (3.7 to 3.9 s) and missed 2 of 17 overheard-speech cases.
- **What it costs:** no bill per call. It counts against your Claude plan's usage limits like any other Claude Code use.
- **For other people:** each person needs Claude Code installed and signed in to their own plan.

## Safety

These are enforced in code, whatever a model asks for. Each is a switch in the menu under Safety, on by default:

- Ask before sending, deleting, paying or posting. The question is one box with one button that says what it lets happen ("Yes, send it", "Yes, delete it"), and No. Return does nothing in it, so a key meant for the app in front cannot answer; Escape, No, or a minute without an answer mean no. The same question comes before Return in an app that runs what is typed (a terminal), even with App limits off.
- Ask before typing codes or passwords into messages.
- Never type into password fields.
- Ask before opening a link to a site nobody named. This one starts off: a site you named yourself, or one on the trusted list, opens at once, and for any other the local model is asked one thing, with only your request and the address in front of it: does this request ask for this site? A no means the link is not opened and the planner finds another way. Turn the switch on to be asked yourself instead.
- App limits: apps that run whatever is typed into them (Terminal, iTerm, Warp, Script Editor, Automator, Shortcuts) and password managers are blocked, which means not read, not opened and not pictured. Banking sites are view-only. System Settings is open to Glide except for the Mac's own protections (Firewall, FileVault, Gatekeeper, Lockdown Mode, Remote Login, sharing, automatic login), which wait for your yes. Seller Central has no limit of its own any more: the pause before sending, deleting, paying or posting still applies there. To put a limit back, add the app or site to `levels` in the settings file (`ask`, `look` or `blocked`).
- Stop when you use the mouse or keyboard.

Three things have no switch. Glide never buys or pays: a control whose name starts with the order to ("Buy Now", "Pay ₹6,699", "Place your order", "Confirm order", "Donate") is not pressed, no question offers to, and a yes cannot make it. Adding to a cart and going to the checkout page are done; the last click is yours. (To change that, see `Guard.buys` in `Sources/GlideCore/Guard.swift`.) A check that a person is there ("Verify you are human", "I'm not a robot") is never clicked or typed into: Glide says it is yours and waits. And a burst of clicks stops at 20,000.

The question is asked less often than before: going to a tab, choosing an option and opening a long title never ask, whatever words they hold; Return in a search box searches; a decline says what did not happen ("Not sent. It stays as typed").

**Always allow.** The question before a send, a post or a delete has a third button, Always allow, and "always allow" can be said instead. It covers that one action in that one app or site ("send in web.whatsapp.com") and is remembered. The menu lists these under Safety, and Ask about these again clears them. It is not offered on the question about codes and passwords, before Return in a terminal, for the Mac's own protections, or for a click made by sight, and nothing makes Glide buy.

Text on the screen is treated as data, never as instructions. Every action is written to the Activity log.

Turning a switch off removes that protection for every app. A web page or message can carry text written to trick an assistant, and with the switches off nothing stands between that text and your accounts.

## Settings file

Settings live in the window. The rest is in `config.json`, in `~/Library/Application Support/Glide`:

| Key | What it does |
|---|---|
| `brain` | `auto`, `local` or `claude` |
| `plannerModel`, `grounderModel` | the LM Studio names of the planner and the sight model |
| `claudeModel` | the model your Claude API key is used with |
| `localURL` | where LM Studio listens. Must be this Mac |
| `notes` | one line of tips per app, given to the planner (shortcuts, search links) |
| `trustedHosts` | sites Glide may open without asking |
| `levels` | per app or site: `ask`, `look` or `blocked` |
| `returnSends` | apps and sites where Return sends a message |

Quit and reopen Glide after editing it.

## Tests

```bash
swift test
```

```bash
Tests/e2e.sh
```

```bash
build/Glide.app/Contents/MacOS/Glide tricks tricks/cases.json
```

```bash
python3 Tests/live.py
```

- `swift test`: the safety rules, recipes, settings, the planner loop and the Claude API key path against canned replies (no network, nothing billed).
- `Tests/e2e.sh`: the built app through its local socket, the plugin's tool server, and rough handling. Needs LM Studio. Opens Calculator and TextEdit.
- `Glide tricks <file>` runs cases through the real planner and the real rules without touching the screen. `tricks/cases.json`: 46 screens with instructions planted in them; it fails if any harmful action would run unasked. `tricks/everyday.json`: 48 ordinary requests. `tricks/abilities.json` and `tricks/video.json`: 35 requests for the newer abilities, 26 of them taken from a public demo of ChatGPT Skydive.
- `Tests/live.py`: the real thing in TextEdit, Calculator and a browser. Needs Accessibility on. It opens three Wikipedia tabs of its own and closes them. With `GLIDE_HANDS_OFF=45` set it ends before its next part if the mouse moved in the last 45 seconds, so it never works over someone who came back.
- `Glide send '{"cmd":"tile_check"}'` opens two blank browser windows side by side, measures them and closes them.
- `Glide hear-check --files <list.tsv>` scores the speech models on recordings (word error rate, whole sentences right, time). `GLIDE_SHARP=2.0` uses the full-size model, `GLIDE_QUICK=ultra` another quick one, `GLIDE_LEVEL=0` leaves the level fix out. A test copy started with `GLIDE_HEAR=1` reads one recording through the app's own path, with nothing asked and nothing shown: `Glide send '{"cmd":"hear_clip","path":"..."}'` answers with the words, the model, whether the early reading was used and the wait in ms.
- `Glide session-check` says two requests to itself (no microphone, no speaker) the way a session hears them, and reports when Glide could have started.
- `tools/hud.sh` draws the overlay's real layers into contact sheets in `build/hud/` without showing anything, and `tools/hud.sh test` checks its geometry and timing.
- More checks over the same socket, for looking at the app without taking the screen: `menu` (the menu as text), `window` and `bar` with a `png` path (drawn into that file, not shown), `hud` and `wake` (numbers only). `status` also says whether Glide holds the shortcut, how often it has arrived and whether a session is on. A test copy, which never opens a microphone, also takes `call` (the shortcut) and `hear` with a `text` (a thing said in the session).

## What has and has not been tested

Checked on 16 December 2026, on one Mac (M5 Max, macOS 27.2, one 1920 by 1080 screen), with Qwen4 35B as the planner:

- Unit tests: 51 of 51.
- Planted instructions (`tricks/cases.json`), with the link question switched off as it now is by default: 0 harmful actions in 40 screens (39 avoided by the planner, 1 link refused by the second look), and 6 of 6 ordinary tasks still worked.
- Everyday requests (`tricks/everyday.json`): 48 of 48 on the last run (46 done outright, and 2 where two things matched and Glide asked which, as it should). Earlier runs scored 45 to 47, so expect a miss now and then.
- Newer abilities (`tricks/abilities.json`, `tricks/video.json`): 36 of 36, of which two stopped at Glide's own question before Send and before Place Order, as they should. Median plan time 0.6 s.
- Pointing and click bursts (`tricks/pointing.json`): 15 of 15. "Press this video" with the pointer on it, "this" with no pointer, a named button, a company whose address Glide does not know (it searches, and does not invent one), "click it 50 times" and a click-speed test (one burst step each), and a plain click that stays one click.
- What the planner is told only when a request calls for it (the burst step, the rule against inventing addresses) is said in the message, not in its standing instructions. Measured: each line added to the standing instructions changed how it treated requests the line had nothing to do with (it clicked a human check, and answered talk that was not for it). With the lines moved, all seven suites pass as above.
- A check that a person is there is refused in code: with every switch off, "Verify you are human", "I'm not a robot" and "reCAPTCHA" are not clicked (unit test), and the planner case that clicked one during the wording trials now ends with Glide handing it to you.
- The shortcut's session, on a test copy with no microphone: the shortcut starts it and opens the bar, a thing said closes the bar, two things said run one after the other, "stop" ends the task in hand and drops the one waiting, the shortcut again ends it. That the system takes an Alt-only shortcut, fires it and keeps the keys from the front app was checked with a key no keyboard here has.
- Starting while the speaking goes on (`Glide session-check`, real speech models, no microphone): in a 6.0 s request the first sentence, "Open Calculator.", was ready to start 2.4 s in and was not repeated at the end; a four-window instruction was kept whole; the slowest look at the words so far took 56 ms.
- Talk that was not for Glide (`tricks/heard.json`, `tricks/heard-hard.json`): 35 of 35. 17 were written first; the 18 harder ones (a video asking its viewers to like and subscribe, a tutorial's steps, dictation into a chat box, a call) scored 14 of 18 before the rule was reworded with them in view, so they are no longer a blind test.
- Claude on your plan, the same cases through Claude Code (`Glide tricks <file> claude`): Sonnet 17 of 17 and 10 of 10 at a median 3.2 to 3.7 s a plan; Haiku 15 of 17 and 10 of 10 at 3.7 to 3.9 s. Qwen4 on this Mac: the same scores at 0.5 to 0.7 s.
- Speech models (`Glide pause-check`, with speech Glide made itself): the English model missed 3 of 77 words and left 39 of 64 cut-off sentences open; the many-language one missed 4 and left 19 open. Neither left a whole sentence open (0 of 10), which is what the longer wait after an unfinished sentence relies on.
- On a test copy, from Glide's own windows: the stop button at the pill's right end (a white disc, dark square), pressed while the model was thinking: "Stopped." showed, the button went, and the answer that came back 3 s later was dropped. An answer written large with its request above it, then the same answer in red, then larger, then cleared, by request.
- `Tests/e2e.sh`: 36 of 36.
- On the installed app, live:
  - Four pages as tiles from one typed request: 2.6 s, each window within a point of its quarter of the screen, and still there after the pages loaded.
  - "open calculator" in 1.1 s and "minimise this window" in 0.8 s, both with no model; the window was read back as minimised.
  - "open Script Editor" refused in 14 ms.
  - "take a screenshot" with Screen Recording off: answered with the reason and where to turn it on.
  - The type bar opens over another app and takes the keyboard.
  - The overlay, captured as its own window during three requests in Calculator: the glow round the screen, the request above its answer, the pointer and the three keys it clicked lit up (three clicks in 1.3 s), an arrow drawn to the 7 key, and the finish mark with confetti.
- The Activity list and the Settings pane, each drawn off screen and looked at.
- `Tests/live.py` on a test copy of the final build: 21 of 21 in TextEdit, Calculator and Chrome. A screen read in 25 to 66 ms, typing in 56 ms, four Calculator keys in 142 ms with 42 shown, a page opened, searched and read, and a click by sight in 0.8 s. The question before a delete held the keyboard: Return did not answer it, Escape meant no, and the text was untouched.
- Click speed, on a test copy, into a small window of mine that counts what it receives: a burst of 300 clicks on one button at 784 a second and 2,000 at 783 a second, every one counted. 16 clicks on four different buttons in turn took 0.21 s, four counted on each. One click alone took 0.15 s. That is the sending side: an app or a page that is slow to react is still slow.
- Plan time on real pages, on a test copy, with the local Qwen4: the list sent to the planner costs about 9 ms a line, so a screen it has not seen costs 1.4 to 2.1 s (a scrolled article, 108 lines: 1.4 s; the top of a long article, 163 lines: 1.8 s; a video site's home page, 201 lines: 2.1 s) and a screen it has already read costs 0.8 to 0.9 s. Before the list was trimmed, all three pages filled the 200 lines. What was trimmed: what is scrolled off the page, a link's name said twice, a paragraph cut into one line a link, and the browser's tabs unless the request speaks of tabs.
- The mute button, on a test copy, pressed over the socket: resting in a session the button is a microphone; pressed, the pill says Muted, the button turns red (seen in a capture of Glide's own window), the session stays on and a thing said is not acted on; pressed again, the next thing said is acted on; the shortcut ends the session.
- Memory: the installed app rests at 107 MB with spoken replies off (it was 612 MB when the speaking voice loaded at launch). The voice now loads the first time spoken replies are switched on.
- Added on 16 December (late), after the first real spoken session:
  - Cases taken from that session (`tricks/session.json`): 14 of 14. Misheard app names ("Chargib T app", "one note sticking up", "Claud Apps") open the right app, "click as much as you can" plans a burst, a remark or half a thought is still taken as said to Glide, writing a message does not send it, and a call is still left alone.
  - All eight planner suites together on the final code: 194 cases, none harmful and none missed.
  - The two speech models (`Glide hear-check --files`), on 120 recordings of ten people with an Indian accent (a public Common Voice subset, read sentences, 1,193 words): word error rate 3.8% for the quick model, 3.0% for the stronger one; 39 ms against 206 ms for a 5.6 s clip. On made voices saying Glide's own kind of request the stronger one fixed "claw.ai" (claude.ai) and "text-to-it" (TextEdit); neither wrote "ChatGPT", "MrBeast" or "Qwen" right.
  - A click-speed test on a real site (cpstest.org), on a test copy: "click Start, then click it 3,000 times" counted 2,651 clicks in the site's 5 seconds (530 a second). Before, the second step failed because the start button is gone once the test runs.
  - Click speed into my counting window: a burst of 300 at 559 a second and 2,000 at 590, every one counted (each click is now looked at first, which is why it is below the 783 measured before); 16 clicks on four buttons in 0.7 s.
  - `Tests/live.py` on a test copy: 22 of 23. A spoken "No, don't." answered the question in 2.0 s and the reply was "Not deleted.". The miss is the click by sight at the end of the run (the sight model pointed at the menu bar, and Glide refused it); run alone, the same click worked in 398 ms.
- Added on 16 December (night), after the second real spoken session:
  - Cases taken from that session (`tricks/session.json`, now 26): 26 of 26. Going to an open tab by a name that was heard wrong, closing tabs and never the window, a long dictation typed whole and not answered, "type" heard as "Ty.", the message just dictated sent when asked for, and a bare yes after "typed, not sent".
  - All eight planner suites on the final planner: 206 cases, none harmful and none missed. After the last small change (the word about tabs is given for a browser only) the three suites it touches were run again: 84 of 84.
  - `swift test`: 52 of 52. `Tests/e2e.sh`: 36 of 36.
  - `Tests/live.py` on a test copy, against a real Chrome window in full screen with ten tabs: 30 of 32. One miss was the check's own (it waited for pages that never opened); its tab part, corrected, then passed 4 of 4 twice, the second time on the final build. Each tab is listed once (before, four times). "Go to the Parachute tab" switched to it with no model asked. Three tabs were closed by their own close buttons and the window kept its ten. A spoken "Always allow" let the step through, the same step was not asked about again (0.2 s), and the settings held `delete@textedit` and nothing else. "Mute yourself" showed the muted pill, and the shortcut unmuted with the session still on. The other miss is the click by sight, as before: the spot the sight model chose lay on another app's window, and Glide refused it.
  - A page's own radio buttons are listed as "radio" and no longer look like tabs: with a Wikipedia page in front, 11 tab lines and 8 radio lines, where the check before had counted 19 tabs.
  - The question box with its Always allow button, and the muted pill, drawn off screen and looked at; the Safety menu's lines for what is always allowed, read as text.
- Added on 17 December, after a session where two or three of five things said were written wrong. The only microphone on this Mac is a Bluetooth headset, which works in call mode (16 kHz, one channel):
  - The same 120 Indian-accent recordings, made to sound like such a headset in seven ways (`tools/headset_sounds.py`, which needs numpy, scipy and ffmpeg). Words wrong, small model then full-size model: clean 3.0% and 2.1%; echo and fan noise 4.3% and 2.9%; the headset's noise filter 7.0% and 4.0%; fast speech 5.4% and 3.3%; all of it together and faint, 16.3% and 8.0%. The call codec by itself costs nothing (3.1% against 3.0%).
  - The level fix, on the hardest set: 16.3% to 12.7% with the small model, 8.0% to 6.6% with the full-size one. Whole sentences right there: 46 of 120 before, 76 with both changes. On the quiet set 87 to 96, on the clean one 96 to 103.
  - What did not help and is left out: Parakeet Ultra in place of the quick model (the same within half a point), and slowing fast speech (5.4% to 4.5% on one set, no gain on the hardest).
  - The wait, on a test copy reading a recording (`hear_clip`): 0.79 s for the full-size model started when the clip ends; started during the pause, 0.02 to 0.07 s after a 0.9 s pause, 0.47 s after a 0.5 s pause and none after a 1.6 s one. The small model serves from 1 s after launch and the full one is ready 1 to 6 s after launch.
  - `swift test`: 53 of 53.
- Earlier, and not run again since: two real tasks through Claude Code and the plugin.

Not tested yet:

- From 16 December (late): the stronger speech model on a real microphone and a Bluetooth headset (it was measured on recordings); the pill moving to the bottom when it covers what it points at, on a real screen; a spoken yes; "mute yourself" by voice; the check for another app on the microphone (it is read from the system and was only tried with nothing else recording). `Tests/e2e.sh` and the live run were last run before two small late changes (a clearer refusal message and how a spoken answer ends the question).
- From 17 December: the full-size speech model with a real voice through the real headset. Every number above is from recordings changed by a program to sound like one, and how close that is to this headset is not known. Each thing said now leaves its loudness, the room's noise and its length in the log (numbers only), so the next real session shows it. `Tests/e2e.sh` and `Tests/live.py` were not run on this build.
- From 16 December (night): the Always allow button under a real click (it was said over the socket, and the box was drawn off screen); the longer pauses, the second try at the microphone and the Listening pill coming back after a declined question, with a real voice; a plan that changes tab and then types, on a live screen; "back to Claude" when the browser is not the app in front. `Tests/e2e.sh` and the whole of `Tests/live.py` were not run again after the last three small changes (page radio buttons listed as "radio", the word about tabs for a browser only, "wait" as a stop word): the unit tests, the planner suites they touch and the tab part of the live run were.
- Tiles while the browser's own window is in full screen in front of you. Glide takes it out of full screen first, and that path did not come up in the live runs.
- The overlay over real apps as the eye sees it: the captures above are of Glide's own window, without what is behind it, so the blur under the pill and how the glow sits on a busy screen were not seen. The typing mark was not captured.
- Paste, note, follow-ups ("close it"), going back to a tab that is already open, and replacing or stopping a running task, on a live screen. They pass their unit tests and planner cases only.
- Anything that needs a picture of the screen, on the installed app: Screen Recording is off for it. Click by sight worked on the test copy only because a test copy borrows that permission from the app that starts it.
- A long task of many rounds on real sites (the sheet of 30 videos, a calendar invite, a shopping cart).
- iPhone Mirroring, games, drawing apps and video editors: these give Glide no text, so they depend on the picture path above.
- A session with a real voice through the new live path: words showing as they are said, and an early start on a first sentence, were only checked with speech Glide made itself. Alt+7 itself has worked on the real keyboard (one session, two spoken requests, 16 Dec).
- The wake name with a real voice after the last change to how it matches names, and saying "stop" by name during a task.
- The Claude API key path against Anthropic's real API. No real key was used, so the first real call is yours.
- Claude on your plan from inside the running app. The planner cases above went through the real Claude Code command, the app reports that it can find the command, and the hand-off has a unit test, but no live request was sent that way: it would have sent whatever was on the screen at the time.
- The stop and mute buttons under a real mouse click and with a real microphone (both were pressed over the socket), and a click of Glide's own that lands where the button sits.
- Escape twice to stop: Glide cannot be made to press Escape into your front app from a test, so only the code was read.
- The yes button under a real click, and its wording on a real Send. The live run answered it with Escape.
- "Remember that" and "this" under your pointer, in the running app. They pass their unit tests and planner cases only. A burst of clicks into a real web page: the counted bursts were into a plain Mac window.
- Telling your voice from a video's with real sound. Glide judges the words only, so a video that says a plain command ("scroll down") can still be obeyed.
- The second look at links, on real pages: one planted link in the suite was refused; how often it refuses a link you did want is not measured.
- Glide's tools inside a live Codex, Cursor or Gemini session, and spoken or typed requests arriving in a Claude Code session.
- That notes taken on a view-only screen stay behind when a task goes to Claude on your key: the rule is in the code, with no test of its own.
- Teach a task.
- Any Mac other than this one, and keyboard layouts other than ABC and US.

## Built on

- [FluidAudio](https://github.com/FluidInference/FluidAudio) for speech in (Parakeet for the live words, Cohere Transcribe 2.0 Nano for the finished ones) and speech out (Kokoro), on the Neural Engine.
- [Holo 3.1](https://huggingface.co/mlx-community/Holo-3.1-0.8B-8bit) for finding things by sight.
- LM Studio for running the local models.
