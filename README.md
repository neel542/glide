# Glide

Glide is a Mac app that works your computer for you. Press Alt+7 (Option+7 on a Mac keyboard) in any app and say what you want, or type it and press Return. Glide reads the screen as text, clicks and types, and writes its answer on screen.

Simple requests run on a model on your own Mac, so nothing leaves it and nothing is billed. Hard requests can go to Claude on your own Claude plan or your own API key, if you turn that on.

There is a [Windows version](windows/README.md) too. It takes typed requests only, and it is newer and less tested than the Mac app.

"Glide" is a working name. This is an early build, made and tested on one Mac. [docs/testing.md](docs/testing.md) lists what has been checked and what has not.

## What you need

- An Apple Silicon Mac on macOS 14 or later.
- Apple's Command Line Tools: `xcode-select --install`. Glide is built from source, and there is no download to double-click yet.
- A planner, the model that decides what to click. Either or both of:
  - [LM Studio](https://lmstudio.ai) with a model loaded, for requests that stay on your Mac.
  - Claude Code signed in to your own Claude plan, or a Claude API key.

With both, the local model answers most requests in under a second and Claude takes the ones it cannot do.

### Which local model

| Your Mac | Load in LM Studio | Memory | Everyday requests planned right |
|---|---|---|---|
| 48 GB or more | Qwen4 35B, 4-bit MLX | about 36 GB | 45 to 48 of 48, about 0.6 s a plan |
| 16 to 32 GB | Holo-3.1-4B, 8-bit MLX | about 5 GB | 33 of 48, about 0.44 s a plan |
| Any | nothing (Claude only) | 0.2 to 0.6 GB for the app | not measured, about 3.5 s a plan |

Glide uses whichever chat model LM Studio has loaded, so there is nothing to set. The small model plans worse and is easier to trick, so use it with Brain on "This Mac first" and the safety switches on.

These numbers come from one Mac Studio (M5 Max, 64 GB) running a modified (abliterated) build of Qwen4 35B. The official build has not been measured here.

To click things that have no readable label, also load `Holo-3.1-0.8B` (8-bit MLX, about 1 GB) and give Glide the Screen Recording permission.

## Install

Clone this repo, then build and open the app:

```bash
./build.sh install
```

```bash
open ~/Applications/Glide.app
```

A small ring appears in the menu bar. Open its menu and click each permission line that says it is off:

- **Accessibility** (required) lets Glide read buttons and fields, click and type.
- **Microphone** is for speaking to it. Speech is turned into text on your Mac.
- **Screen Recording** (optional) is only for clicking things that have no readable label.

The first launch downloads the speech models: about 1.2 GB, or about 4.7 GB on a Mac with 32 GB or more, where Best hearing is on to start with. Until they arrive the bar says so and you can type.

macOS ties the Accessibility switch to the app's signature, so each rebuild looks like a new app and the switch has to be turned on again. To stop that, make a certificate once: Keychain Access, Certificate Assistant, Create a Certificate, name `Glide Dev`, type Code Signing. `build.sh` uses it when it is there.

## Use it

1. Press **Alt+7**. A bar opens and Glide starts listening.
2. Say what you want and stop talking, or type it and press Return.
3. Glide does it and writes what it did at the top of the screen. It keeps listening for the next thing.
4. Press **Alt+7** again to stop listening.

Things to try:

- "Open Chrome and go to github.com."
- "Open Wikipedia, YouTube and Google side by side."
- "Go to the WhatsApp tab."
- "Type: I will be ten minutes late." (It types and does not send.)
- "Show me where the search box is."
- "Close the Wikipedia tabs."
- "Stop." (Or press Escape twice, or touch the mouse.)

A glow round the screen shows what Glide is doing: cyan while your Mac thinks, violet while Claude does, amber while it waits for your yes, red when it stopped. A small button beside Glide's writing stops a task, or mutes the microphone when nothing is running.

[docs/using.md](docs/using.md) has the rest: saying its name instead of pressing a key, dictating long messages, names it should spell your way, teaching it a task, the Activity list and every setting.

## What it will not do

These rules are in code, so no model and no web page can talk Glide out of them.

- It asks before sending, deleting or posting. The question has one button that says what it allows ("Yes, send it"), and Always allow if you do not want to be asked in that app again.
- It asks before typing a password or a one-time code into a message, and it does not type into password boxes.
- It stays out of Terminal and password managers, and only looks at banking sites.
- It stops when you touch the mouse or keyboard.
- It never buys or pays. It will fill a cart and go to the checkout page, and the last click is yours.
- It never clicks an "I'm not a robot" check.

The first four are switches in the menu under Safety, on to start with. Buying and the robot check have no switch. Turning a switch off removes that protection in every app. A web page or a message can carry text written to trick an assistant, and with the switches off nothing stands between that text and your accounts.

Text on the screen is treated as data and never as instructions. Every request and every step is kept in the Activity list, on your Mac.

## Claude for the hard tasks

Glide tries the cheapest thing first: a saved recipe, then a request it knows by heart ("open Chrome", "scroll down"), then the local model. A task goes to Claude only when the local model passes it on or fails twice, or when you set Brain to "Claude only". There are three ways to give Glide a Claude:

- **Your Claude plan, with nothing to keep open.** Settings, Brain, "Claude, on your Claude plan". Glide asks through the Claude Code command already signed in on your Mac. A plan takes 3.2 to 3.7 s and counts against your plan's limits like any other Claude Code use.
- **A Claude Code session with the plugin.** Menu, Connect to an AI app, Claude Code with voice. This costs the least per task, and it is the only way a spoken request reaches a Claude Code session. See [plugin/README.md](plugin/README.md).
- **Your API key.** Menu, Claude API key, Add a key. The key is kept in your Mac's Keychain. Anthropic bills each call, and the menu shows today's calls and an estimate in dollars.

What Claude is sent: your words, the screen as text, the steps already done and the lines you asked Glide to remember. Apps marked view-only or blocked are never sent. With Brain on "This Mac only" nothing is sent.

## Use Glide from another AI app

Glide's tools work in any app that speaks MCP. From the menu, open **Connect to an AI app** and pick Claude Code or Codex, or copy the setting for Cursor, the Claude desktop app, Gemini CLI or Windsurf. Then ask that app in plain words, for example "use Glide to open Calculator and work out 17 times 23". Glide's safety rules apply whichever app is asking.

## More

- [docs/using.md](docs/using.md): everything Glide can do, and the settings file.
- [docs/testing.md](docs/testing.md): how to run the tests, what was measured and what has never been tried.
- [plugin/README.md](plugin/README.md): the Claude Code plugin.
- [windows/README.md](windows/README.md): Glide for Windows.

## Built on

- [FluidAudio](https://github.com/FluidInference/FluidAudio) for speech in (Parakeet for the live words, Cohere Transcribe 2.0 for the finished ones) and speech out (Kokoro), on the Neural Engine.
- [Holo 3.1](https://huggingface.co/mlx-community/Holo-3.1-0.8B-8bit) for finding things by sight.
- LM Studio for running the local models.
