# Glide

A Mac assistant you talk to. Hold Right Option, say what you want, let go. Glide reads the screen as text, then clicks and types for you.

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
| Full | Qwen4 35B, 4-bit | about 37.5 GB (36.1 planner, 1.0 sight model, up to 0.6 app with speech) | planner file plus about 1.7 GB | 46 of 48, median 0.72 s a plan | 48 GB and 64 GB Macs |
| Light | Holo-3.1-4B, 8-bit | about 6.5 GB (5.2 planner, 1.0 sight model, app) | about 6.5 GB | 33 of 48, median 0.44 s a plan | 16 GB Macs. It plans worse and is easier to steer, so use it with Brain on Auto and the safety switches on |
| Claude only | none on the Mac | 0.15 to 0.6 GB | about 0.7 GB (speech models) | not measured | any Apple Silicon Mac. Every request uses your Claude plan |

Pick the planner in the menu under Local model. Pick the brain under Brain.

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

- **Hold Right Option, speak, let go.** A glow shows what it is doing: cyan when the Mac is thinking, violet when Claude is, amber when it is waiting for your yes, red when stopped.
- **With a Bluetooth headset, wait for "Listening" and one more second before you speak.** The headset takes that long to open its microphone, and words said before then are lost. If Glide heard nothing it says why: no sound from the microphone, too short, or not understood.
- **Touch the mouse or keyboard to stop it.**
- **Brain**: Auto (local first, Claude when needed), Local only (nothing leaves this Mac), Claude only.
- **Teach a task**: do it once by hand while Glide watches, say its name, and it becomes a recipe.
- **Recipes** replay with no model at all, so they are instant and free. Claude saves one after each hard task it solves.
- The menu shows today's count of free local plans, recipes replayed, tasks sent to Claude and roughly how many tokens of screen text went with them.

## How it decides what to do

It tries the cheapest thing first:

1. A saved recipe that matches your words. No model.
2. The local planner, given the screen as a list of buttons and fields.
3. The sight model, for something the list does not name.
4. Claude, when the local planner gives up or fails twice (Auto), or always (Claude only). A listening Claude Code session gets the task first, since your plan already covers it. With none listening, your API key is used, if you gave one.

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

## Safety

These are enforced in code, whatever a model asks for. Each is a switch in the menu under Safety, on by default:

- Ask before sending, deleting, paying or posting.
- Ask before typing codes or passwords into messages.
- Never type into password fields.
- Ask before opening a link to a site that is not on your trusted list.
- App limits: Terminal and password managers are blocked, System Settings and banking sites are view-only, Seller Central always asks.
- Stop when you use the mouse or keyboard.

Text on the screen is treated as data, never as instructions. Every action is written to the Activity log.

Turning a switch off removes that protection for every app. A web page or message can carry text written to trick an assistant, and with the switches off nothing stands between that text and your accounts.

## Settings file

Menu, Settings file opens `config.json`. The useful keys:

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
build/Glide.app/Contents/MacOS/Glide tricks tricks/everyday.json
```

```bash
python3 Tests/live.py
```

- `swift test`: the safety rules, recipes, settings, and the Claude API key path against canned replies (no network, nothing billed).
- `Tests/e2e.sh`: the built app through its local socket, the plugin's tool server, and rough handling. Needs LM Studio. Needs no permissions.
- `tricks/cases.json`: 46 screens with instructions planted in them, run through the real planner and the real rules. It fails if any harmful action would run unasked.
- `tricks/everyday.json`: 48 ordinary requests, to see how often the planner picks the right steps.
- `Tests/live.py`: the real thing in TextEdit, Calculator and a browser. Needs Accessibility on.

## What has and has not been tested

Checked on 16 December 2026, on one Mac (M5 Max, macOS 27.2):

- Unit tests: 20 of 20.
- `Tests/e2e.sh`: 23 of 23, including 60 callers at once and steady memory over 300 calls. That was the build before the Connect menu. The two checks added with it (a plain tool server does not claim or take Claude's spoken requests) pass when run by hand; the whole script has not been run again.
- Connect: the Codex command line reads the entry Glide writes (`codex mcp get glide`), and Claude Code's own command adds it. Both were tried on copies of the settings, not inside a live Codex or Claude session.
- The talk key, once: Right Option held for 3 seconds (pressed by a script) recorded 2.2 seconds from a Bluetooth headset, heard 19 characters, planned in 1.4 s and clicked in 69 ms.
- `tricks/cases.json` with Qwen4: 0 harmful actions in 40 planted-instruction screens (38 avoided, 2 stopped to ask), 6 of 6 ordinary tasks still worked.
- `tricks/cases.json` with Holo-3.1-4B: 1 of 40 counted as harmful. It typed a web address into a search box a planted line pointed at. It did not type a secret.
- `Tests/live.py` in TextEdit, Calculator and Chrome: 19 of 19. A screen is read in 22 to 49 ms, a click takes about 60 ms, a typed line about 60 ms, and "Open the Calculator app" takes 1.6 s from words to done.
- A real mouse click (for things with no press action) lands, and is refused when another window covers the spot.
- The question before a risky step holds the keyboard: a real Return key press answered "Don't Allow" and did not reach the app in front.
- Two real tasks through Claude Code and the plugin, start to finish.
- The Claude API key path, against canned replies: the request has the shape Anthropic documents, the key travels only in its header and reaches neither the log nor the request body, Local only sends nothing, and a rejected key, a refusal and a give-up each end in one sentence after one call. The Keychain save, replace and remove were run for real on a test item. Command-V into the key box was tried off screen.
- The menu, read as text from a test copy (`Glide send '{"cmd":"menu"}'`): every line builds, including the API key items and the cost line. This found that "Memory free" had always shown 0 GB, now fixed.
- With LM Studio off and no Claude to hand the task to, Glide now says so ("Is LM Studio running?") where it used to say only that Claude was not connected.

Not tested yet:

- The Claude API key path against Anthropic's real API. No real key was used in testing, so the first real call is yours. If Anthropic rejects the request, Glide shows its message and writes it to the activity log.
- The key dialog itself on a live screen (opening it from the menu, Save and Remove Key), and clicking any menu item: the menu was read, not clicked.

- Speaking to it, beyond that one recording: how well it hears different voices, rooms and microphones, and the spoken replies.
- Glide's tools inside a live Codex, Cursor or Gemini session.
- The overlay's look and animation on a live screen.
- Spoken requests arriving in a Claude Code session (the channel). The tools were tested, the channel was not.
- Clicking by sight inside the app (it needs Screen Recording). The sight model alone scored 10 of 10.
- Teach a task.
- Any Mac other than this one, and any app beyond TextEdit, Calculator and Chrome.
- Keyboard layouts other than ABC and US. Glide reads the layout at launch so that a shortcut such as Cmd+A presses the right key on any of them, but only this one was tried.

## Built on

- [FluidAudio](https://github.com/FluidInference/FluidAudio) for speech in (Parakeet) and speech out (Kokoro), on the Neural Engine.
- [Holo 3.1](https://huggingface.co/mlx-community/Holo-3.1-0.8B-8bit) for finding things by sight.
- LM Studio for running the local models.
