<p align="center">
  <img src="assets/lockup.png" alt="Glide" width="300">
</p>

<p align="center">
  <b>The best free Skydive alternative for Mac.</b><br>
  Say or type what you want done. Glide clicks and types it for you, with a model that runs on your own Mac.
</p>

## Download

For a Mac with Apple silicon on macOS 14 or later. Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/neel542/glide/main/install.sh | sh
```

It downloads the latest release, checks its SHA-256 checksum, and puts Glide in `~/Applications`. No admin password. [Read the script](install.sh) first if you like.

Or download [Glide-mac.zip](https://github.com/neel542/glide/releases/latest/download/Glide-mac.zip) yourself, unzip it, move `Glide.app` into `~/Applications`, and run this once:

```bash
xattr -dr com.apple.quarantine ~/Applications/Glide.app
```

Glide is not notarized by Apple (that needs a paid developer account), so macOS refuses to open a downloaded copy until that line clears the "downloaded from the internet" flag.

Then open Glide, turn on Accessibility from the bird in the menu bar, and [pick a model for your Mac](#pick-a-setup-for-your-macs-memory).

On Windows, download [Glide.exe](https://github.com/neel542/glide/releases/latest/download/Glide.exe). It takes typed requests only. You can also [build Glide from source](#build-from-source).

<p align="center">
  <img src="docs/shots/listening.png" alt="Glide's pill at the top of the screen, writing out a request while it is spoken" width="720">
</p>

Glide is a Mac app that works your computer for you. Press Alt+7 (Option+7) in any app and say what you want, or type it and press Return. Glide reads the screen as text, clicks and types, and writes its answer at the top of the screen.

It does the job of OpenAI's ChatGPT Skydive, in a different way:

- **It runs on your Mac.** Everyday requests are planned by a model in LM Studio on your own Mac. Your screen stays on it, and nothing is billed.
- **It costs nothing.** Skydive comes with ChatGPT's Pro and Business Premium plans. Glide needs no plan.
- **It can hand hard tasks to Claude or ChatGPT**, on the plan you already pay for, if you connect one.

There is a [Windows version](windows/README.md) too. It takes typed requests only, and it is newer and less tested than the Mac app.

This is an early build, made and tested on one Mac. [docs/testing.md](docs/testing.md) lists what has been checked and what has not.

## See it work

On the model on this Mac: it searches DuckDuckGo in 1.2 s, then plays the first skydiving video in 1.7 s. The blue glow means the Mac's own model is working.

<p align="center"><img src="docs/demo/glide-local-model.gif" alt="Glide on the Mac's own model: it searches DuckDuckGo for skydiving videos, then plays the first one" width="720"></p>

Connected to Claude: asked for the top story on Hacker News, Claude opens the site, reads the page and answers in 12 s. The violet glow means Claude is working.

<p align="center"><img src="docs/demo/glide-with-claude.gif" alt="Glide connected to Claude: it opens Hacker News and answers with the top story and its points" width="720"></p>

Both were filmed live with no cuts, in a Chrome guest window.

## How fast it is

Measured on the Mac Glide is built on, a Mac Studio (M5 Max, 64 GB), with Qwen4 35B as the model on the Mac:

| Test | Result |
|---|---|
| The 5-second click test on cpstest.org | 3,000 clicks counted, about 575 a second |
| Open four pages side by side, one window each | 2.8 s |
| Open WhatsApp | 2.2 s |
| One plan from the model on the Mac | about 0.6 s |
| A whole request, over 216 real ones | 2.1 s in the middle |
| What a request costs on the Mac's own model | $0 |

OpenAI says Skydive clicks more than 300 times a minute at its fastest. That number comes from a different test (a moving target), so the two are not a straight comparison.

## What it can do

- Open apps and sites, and go to a tab that is already open ("go to the WhatsApp tab").
- Open two to six pages side by side, one window each.
- Click, type, scroll, press shortcuts, make a window full screen, and close tabs by name.
- Click one thing thousands of times in a burst, for click tests and games.
- Type a message you dictate, word for word, without sending it.
- Answer a question about what is on the screen.
- Circle something or draw an arrow to it ("show me where the search box is").
- Remember what you tell it to ("remember that my work profile is the second one").
- Learn a task you do once by hand, then repeat it with no model at all.
- Work as a set of tools inside Claude Code, Codex and other AI apps.

[docs/using.md](docs/using.md) covers all of it.

## Pick a setup for your Mac's memory

Glide is built and tested on a Mac Studio with 64 GB. To see your Mac's memory, open the Apple menu and choose About This Mac. Then use its row:

| Your Mac | Load in LM Studio | Glide and its models use | Everyday requests planned right |
|---|---|---|---|
| **16 GB** | Holo-3.1-4B, 8-bit MLX | about 6.5 GB | 33 of 48, about 0.44 s a plan |
| **32 GB** | Holo-3.1-4B, plus Holo-3.1-0.8B, both 8-bit MLX | about 11 GB, with Best hearing | 33 of 48, about 0.44 s a plan |
| **64 GB** | Qwen4 35B-A3B, 4-bit, plus Holo-3.1-0.8B | about 40 GB, with Best hearing | 45 to 48 of 48, about 0.6 s a plan |
| **Any Mac** | nothing (Connected AI only) | 0.2 to 0.6 GB | Claude: about 3.5 s a plan. ChatGPT: 45 of 48, about 7.5 s a plan |

The model names to paste into LM Studio's search are `mlx-community/Holo-3.1-4B-8bit`, `mlx-community/Holo-3.1-0.8B-8bit` and `mlx-community/Qwen4-35B-A3B-4bit`. Glide uses whichever chat model LM Studio has loaded, so there is nothing to set.

What the rows mean:

- **Memory used** adds up Glide, its speech models and the models in LM Studio. What is left over is for macOS and your other apps: about 9 GB on a 16 GB Mac, 21 GB on 32 GB and 24 GB on 64 GB.
- **Download** is about the same as the memory used: 6.5 GB, 11 GB or 38 GB. Glide itself is 26 MB.
- **Speeds** were measured on an M5 Max. A base M1 or M2 is slower, and nobody has timed one yet.
- **The 4B model** plans worse than Qwen4 and is easier to trick, so on 16 and 32 GB keep Mode on "This Mac, then the connected AI" and leave the safety switches on.
- **Qwen4 35B** needs more memory than a 32 GB Mac lets a model have.
- **Holo-3.1-0.8B** finds things that have no readable label, by sight, and needs the Screen Recording permission. On 16 GB you can leave it out.
- **Best hearing** is a bigger speech model (4.1 GB) that gets about half as many words wrong through a headset microphone. It is on to start with on Macs with 32 GB or more.

**Other amounts of memory.** An 8 GB Mac can use Connected AI only. For 24 GB use the 16 GB row, and for 36 or 48 GB the 32 GB row. Qwen4 35B may just fit on 48 GB, but nobody has tried it. Or give this README to your coding agent, tell it how much memory your Mac has, and let it choose.

## Build from source

The [download](#download) is the quick way. To build it yourself you need an Apple Silicon Mac on macOS 14 or later, and Apple's Command Line Tools (`xcode-select --install`).

1. Get the code:

```bash
git clone https://github.com/neel542/glide && cd glide
```

2. Build it and copy it to your Applications folder:

```bash
./build.sh install
```

3. Open it:

```bash
open ~/Applications/Glide.app
```

A bird appears in the menu bar. Open its menu and click each permission line that says it is off:

- **Accessibility** (required) lets Glide read buttons and fields, click and type.
- **Microphone** is for speaking to it. Your speech is turned into text on your Mac.
- **Screen Recording** (optional) lets Glide look at a picture of the screen: for things with no readable label, games, drawings, photos and screenshots.

The first launch downloads the speech models: about 1.2 GB, or about 4.7 GB on a Mac with 32 GB or more, where Best hearing is on to start with. Until they arrive the bar says so and you can type.

Then install [LM Studio](https://lmstudio.ai) and load the model from your row of the table above. Or skip LM Studio and connect Claude or ChatGPT instead (see below).

### Or let your coding agent set it up

Paste this into [Claude Code](https://claude.com/claude-code), Codex or any coding agent, and answer its questions:

```text
Set up Glide on my Mac for me. Glide is a free app that works my Mac from typed or spoken requests.
Its code is at https://github.com/neel542/glide and its README explains the install.

1. Check that this Mac has Apple silicon and macOS 14 or later, and how much memory it has.
   If it does not have Apple silicon or macOS 14, stop and tell me.
2. Install Xcode's command line tools if they are missing.
3. Clone the repo into my home folder and run ./build.sh install in it.
4. Ask me what should do the thinking: a model on this Mac in LM Studio, Claude or ChatGPT on my
   own plan, or both. For a model on this Mac, pick the row of the README's memory table that fits
   this Mac and walk me through loading it in LM Studio.
5. Open ~/Applications/Glide.app and tell me where the Accessibility and Microphone switches are,
   one click at a time. I turn them on myself.

Before you install or download anything, tell me what it is and wait for my yes.
```

macOS ties the Accessibility switch to the app's signature, so each rebuild looks like a new app and the switch has to be turned on again. To stop that, make a certificate once: Keychain Access, Certificate Assistant, Create a Certificate, name `Glide Dev`, type Code Signing. `build.sh` uses it when it is there.

## Use it

1. Press **Alt+7**. A bar opens and Glide starts listening.
2. Say what you want and stop talking, or type it and press Return.
3. Glide does it and writes what it did at the top of the screen. It keeps listening for the next thing.
4. Press **Alt+7** again to stop listening.

On a keyboard where Alt+7 types a character you need (German-style layouts), the first launch picks Alt+Space instead. Settings, Shortcut changes it.

Things to try:

- "Open Chrome and go to github.com."
- "Open Wikipedia, YouTube and Google side by side."
- "Open cpstest.org in a new Chrome window and do the 5 second click test as fast as you can."
- "Go to the WhatsApp tab."
- "Type: I will be ten minutes late." (It types and does not send.)
- "Show me where the search box is."
- "Close the Wikipedia tabs."
- "Stop." (Or press Escape twice, or touch the mouse.)

A glow round the screen shows what Glide is doing: cyan while your Mac thinks, violet while Claude or ChatGPT does, amber while it waits for your yes, red when it stopped. A small button beside Glide's writing stops a task, or mutes the microphone when nothing is running.

Every request is kept in the window's Activity list, with each step, how long it took and where it was planned:

<img src="docs/shots/activity.png" alt="Glide's Activity list: four requests with their steps and times" width="720">

## Change the model

Open the window from the menu bar bird and choose Settings. Under **Thinks with**:

- **Mode** picks where the thinking happens: This Mac only (nothing leaves it), This Mac, then the connected AI, or Connected AI only.
- **Connected AI** is None, Claude or ChatGPT, each on your own plan.
- **Local model** is the model in LM Studio. "The one that is loaded" follows whatever LM Studio has loaded.

Or ask Glide: "which model are you using?", "change the model to Claude", "use the local model".

<img src="docs/shots/settings.png" alt="Glide's Settings: Thinks with, Voice, Safety, Overlay and Teach" width="720">

## Connect Claude or ChatGPT

Glide tries the cheapest thing first: a saved task, then a request it knows by heart ("open Chrome", "scroll down"). What plans the rest depends on the Mode:

- **This Mac only.** The model in LM Studio plans everything and nothing leaves your Mac.
- **This Mac, then the connected AI.** Your Mac goes first. A task goes to Claude or ChatGPT only when the model on your Mac passes it on or fails twice.
- **Connected AI only.** Claude or ChatGPT plans everything, so you need no model on your Mac.

The connected AI is:

- **Claude, on your Claude plan.** Glide asks through the Claude Code command already signed in on your Mac. A plan takes 3.2 to 3.7 s and counts against your plan's limits like any other Claude Code use.
- **ChatGPT, on your ChatGPT plan.** Glide asks through the Codex command inside the ChatGPT app, signed in as you. A plan takes 6 to 11 s and reads about twice the tokens a Claude plan does. On a plan below Pro, about 160 plans in an hour used up the limit, so ChatGPT suits "This Mac, then the connected AI" better than Connected AI only. That command is a coding agent, so Glide switches off its shell and its other tools, and throws an answer away if a tool was used to make it. ChatGPT only writes the plan.

Claude can be reached two more ways:

- **A Claude Code session with the plugin.** Menu, Use Glide from another app, Claude Code with voice. This costs the least per task, and it is the only way a spoken request reaches a Claude Code session. See [plugin/README.md](plugin/README.md).
- **Your API key.** Settings, Claude API key, Add. The key is kept in your Mac's Keychain. Anthropic bills each call, and the Activity list shows what each request cost and today's total.

A task Claude or ChatGPT worked out is saved, so the same request next time runs with no model at all.

What the connected AI is sent: your words, the screen as text, the steps already done and the lines you asked Glide to remember. Apps marked view-only or blocked are never sent. In "This Mac only" nothing is sent.

## What it will not do

These rules are in code, so no model and no web page can talk Glide out of them. Each is a switch in Settings, under Safety:

- **Ask before sending, deleting, paying or posting.** The question has one button that says what it allows ("Yes, send it"), and Always allow if you do not want to be asked again in that app.
- **Ask before typing codes or passwords** into a message.
- **Never type into password fields.**
- **Ask before opening unfamiliar links.** This one starts off: a link to a site nobody named is checked by the model on your Mac instead.
- **App limits.** Terminal and password managers are off limits, and banking sites are look-only.
- **Stop when I use the mouse or keyboard.**

Two things have no switch. Glide never buys or pays: it will fill a cart and go to the checkout page, and the last click is yours. And it never clicks an "I'm not a robot" check.

Turning a switch off removes that protection in every app. A web page or a message can carry text written to trick an assistant, and with the switches off nothing stands between that text and your accounts.

Text on the screen is treated as data and never as instructions.

## Use Glide from another AI app

Glide's tools work in any app that speaks MCP. From the menu, open **Use Glide from another app** and pick Claude Code or Codex, or copy the setting for Cursor, the Claude desktop app, Gemini CLI or Windsurf. Then ask that app in plain words, for example "use Glide to open Calculator and work out 17 times 23". Glide's safety rules apply whichever app is asking.

## More

- [docs/using.md](docs/using.md): everything Glide can do, and the settings file.
- [docs/testing.md](docs/testing.md): how to run the tests, what was measured and what has never been tried.
- [plugin/README.md](plugin/README.md): the Claude Code plugin.
- [windows/README.md](windows/README.md): Glide for Windows.

## Built on

- [FluidAudio](https://github.com/FluidInference/FluidAudio) for speech in (Parakeet for the live words, Cohere Transcribe 2.0 for the finished ones) and speech out (Kokoro), on the Neural Engine.
- [Holo 3.1](https://huggingface.co/mlx-community/Holo-3.1-0.8B-8bit) for finding things by sight.
- [LM Studio](https://lmstudio.ai) for running the models on your Mac.

## Licence

MIT. You may use, change and share Glide, in paid work too, as long as the [LICENSE](LICENSE) file stays with it.
