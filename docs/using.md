# Using Glide

Everything Glide can do, how it decides, how to give it Claude, the safety rules and the settings file. For installing it, see the [README](../README.md).

## Everything it does

- **Press Alt+7 (Option+7) in any app.** Glide starts listening and a bar opens for typing. Say what you want and stop talking. Glide does it, then keeps listening for the next thing. Or type the request and press Return. Escape closes the bar. Press the shortcut again to stop listening. The same box is at the top of Glide's window, and the menu bar icon has Talk to Glide and Type a request.
- **While it listens** the menu bar icon is filled in and a small "Listening" pill stays at the top of the screen. Things said while a task runs wait their turn; "stop" ends the task and drops what was waiting. Three minutes with nothing said ends the session. With a Bluetooth headset the open microphone keeps it in call mode (music sounds worse) until you stop listening.
- **It follows you as you speak.** Your words show in the bar, or in the pill, about every second while you are still talking. A first sentence that needs no thought ("Open Chrome.", "Go to github.com.") starts at once, while you say the rest. Anything longer is understood whole, once you stop: cut into sentences, "his channel" or "the second one" would lose what they point at.
- **The shortcut is two keys.** The system holds it for Glide, so either Alt key works, it needs no permission, and the keys never reach the app in front. Change it in Settings, Shortcut, to Alt+7, Alt+Space or Control+Space. On a keyboard where Alt+7 types a character you need (German-style layouts), a first launch picks Alt+Space.
- **Or say its name.** Settings, Listen for the name, then "Jarvis, open Chrome". The name is yours to change. While it waits the microphone is open, which puts a Bluetooth headset in its call mode (music sounds worse), so it is off unless you turn it on.
- **Answers are written on screen, large,** in the pill at the top, with your request small above them. After a task that changed something, the line is made from the steps that ran ("Opened Calculator, then pressed cmd+w."), so it cannot claim a click that did not happen. What Glide is doing stays small. Speak replies is a switch, off by default. When Glide points at something or works on something that lies under the pill, the pill moves to the bottom of the screen until the task is over, so the thing shown is never under the words about it.
- **You can say how it is written**, while an answer is showing: "write that in red", "make it way bigger", "get rid of that". These change Glide's own writing at once, with no model asked. Settings, Overlay, Size sets how large everything is drawn (Large to start with).
- **One button sits at the right end of the pill.** While a task of Glide's own runs it is a stop button: one click ends the task, and an answer still on its way is dropped. While Glide is listening and resting it is a microphone: click it to mute. Muted, it turns red, the microphone is closed, nothing heard is acted on and the session stays; click again to listen. It is the only part of the overlay that takes a click. Pressing Escape twice quickly stops a task from any app.
- **What you say in a session is taken as said to it.** Only when something else may be talking (another app is using the microphone, such as a call or a dictation tool, or sound is playing through speakers) does the planner decide whether each thing heard was for Glide. What it leaves alone shows one line, "Heard, but not taken as said to me", so you know why nothing happened. Say the name ("Jarvis, ...") and it is always for Glide. Settings, Ignore talk that is not for (its name), turns the deciding off.
- **Two speech models hear you.** A quick one writes the live words and finds the pauses. A stronger one writes each finished thing you said, as clean text with no "um" and no false starts. With Best hearing on (Settings, Voice, or the menu; on by default on a Mac with 32 GB or more) that is Cohere Transcribe 2.0 at full size: 4.1 GB, fetched once, and about half as many words wrong from a headset microphone. It needs 0.8 s a reading, so it starts a quarter second into your pause and is usually done before the pause is. With Best hearing off it is the Nano (about 590 MB, 0.2 s). A faint recording is brought up to a normal level first. If both do not hear about the same amount, the quick one's words are used, so a sentence is never made up over noise. A name it still gets wrong is matched to the apps on your Mac ("Chargib T" is read as ChatGPT).
- **Names it should know.** No speech model can know how you spell a colleague or a product. List them in Settings, Voice, Names it should know ("Asha, Turnstile"). A heard word that is four letters in five the same as a listed name is written as that name, and the planner is given the list for names heard as two words. Keep the list short: an ordinary word that close to a listed name is changed too.
- **Answer its question by voice.** When Glide asks before a risky step, say "yes" or "send it", or "no" or "don't". "No, go back instead" is taken as the no and as your next request. A request that is only the order ("Send it.") is the yes already, so it is not asked back.
- **"Mute yourself"** closes the microphone, as the button does. Muted, the pill says how to come back: click the red microphone, press the shortcut (muted, it unmutes and the session goes on), or choose Unmute the microphone in the menu.
- **It waits for you to finish.** A request it knows by heart starts after half a second of silence, a finished sentence after 0.9 s, a half-finished one after 1.6 s. "Wait" or "hold on" stops what is running and is answered at once, with no model asked.
- **Tabs by name.** "Go to the WhatsApp tab" or "back to Claude" switches to the tab that is already open and opens nothing, also when the name was heard a little wrong, and also when the tab is in another window of the same browser (another profile, for one). "Close the Wikipedia tabs" closes those tabs one by one, each by its own close button; the window is closed only when you say window.
- **Dictate a message.** "Type: ..." puts your words in the box whole, without answering a question that is in them and without sending. You can talk for up to two minutes without a pause and it stays one message. What you say next is added after what the box already holds. To replace it, say so ("no, write this instead"). Glide remembers what it typed for ten minutes, so "send the message", "write it again here" or "put back what I said" needs no repeat.
- **Steer by single words**: "left", "down", "press enter", "scroll down" press that key at once, so a game or a list can be driven by voice. "Hang up" or "that's all" ends the listening session.
- **"Circle the ..." and "show me where ... is"** draw a ring or an arrow on the thing and touch nothing.
- **"This" means what your pointer is on.** Point at a video, a button or a row and say "open this", "press this" or "what is this". With no pointer on anything, "this" is the thing in use: the video that is playing, the row that is selected.
- **Many clicks on one thing are one step**: "click it 50 times", or a click-speed test, goes as one burst of real clicks, about 560 to 590 a second on the test Mac, up to 20,000 in a step. Where a page swaps its start button for a click area the clicking carries on in the same place, and it ends when the test's result comes up. Clicks on different things in one plan go about 40 ms apart.
- **"Remember that ..."** keeps a line for every later plan ("remember that my work browser profile is the second one"). Up to 20 lines are kept, in `memory.txt` on this Mac. They go with every plan to whichever model plans it, so a task that goes to Claude takes them along. "Forget everything you remember" empties the file.
- **A glow round the screen shows what it is doing**: cyan when the Mac is thinking, violet when the connected AI is, amber when it waits for your yes, red when it stopped. Glide's own pointer glides to what it clicks and the thing lights up; a field being typed into stays outlined; a finished task ends with a check mark. Confetti is kept for when you ask for it ("and celebrate") or for a task that took more than a minute, so it stays a celebration. With Reduce Motion on in System Settings, things fade instead.
- **A new request replaces the one in hand. "Stop" ends it,** and so does the stop button. Touching the mouse or keyboard stops it too.
- **Follow-ups work**: "open Chrome", then "close it". Glide keeps the last four exchanges for ten minutes, on this Mac only.
- **Activity** (in the window) lists every request: what you asked, what Glide said, each step, how long it took, where it ran and what Claude cost. Clear empties it.
- **Thinks with**: This Mac only (nothing leaves it), Hybrid (this Mac first, then the connected AI), or Connected AI only (no local model needed). The connected AI is Claude or ChatGPT, each on your own plan (see below). Claude can also be reached through a Claude Code session with the plugin, or your API key.
- **Teach a task**: do it once by hand while Glide watches, say its name, and it becomes a recipe. A recipe replays without asking a model, so it is instant and free.

What it can do in one request: open apps and sites, go to a tab that is already open, open two to six pages as tiles, click, type, paste a table, press shortcuts, scroll, make a window full screen, minimise or close it, hide the other apps, carry facts from one screen to the next, answer a question from the screen or from what the model knows, draw an arrow to something ("show me where the limit is"), and save a screenshot. With Screen Recording on it can also look at a picture of the screen when the app gives it no text (games, drawings, photos).

## How it decides what to do

It tries the cheapest thing first:

1. A recipe that matches your words. It replays without a model.
2. A plain request ("open Chrome", "go to github.com", "google air fryers", "full screen", "scroll down", "take a screenshot"). These are done without a model too.
3. The local planner, given the screen as a list of buttons and fields. It gets up to twenty rounds of plan, act and look again. The same steps on an unchanged screen end the task.
4. A picture of the screen, for the local model only, when the list has nothing to go on (needs Screen Recording).
5. The connected AI, when the local planner passes the task on, fails twice, or can only answer a request of eight words or more with a question back (Hybrid), or always (Connected AI only). A question to you is the last resort: the connected AI is asked first, because it may know what the local model did not. The AI you picked gets the task. If you picked Claude or nothing and a Claude Code session is listening, that session gets it, since your plan already covers it. Your API key comes last, if you gave one. With nothing connected, the local model is told so and carries on itself.

## Connect it to an AI app

Glide's four tools work in any app that speaks MCP. From the menu bar icon, open **Use Glide from another app**:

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

With Glide running, choose **Use Glide from another app, Claude Code with voice** in the menu, or start the launcher yourself (`build.sh install` puts a copy beside Glide's settings):

```bash
~/Library/Application\ Support/Glide/plugin/start.sh
```

It starts Claude Code with Glide and none of your other connectors, skills or settings, which is where most of the cost of a request comes from. Measured on the same Calculator task with Sonnet 5.5:

| | Tokens Claude read as new | Tokens re-read from cache | Time |
|---|---|---|---|
| A full setup (30 connectors, 200 skills) | about 110,000 | about 67,000 | 21 s |
| `start.sh` | about 7,100 | about 20,000 | 14 s |

Two more things keep it cheap:

- **Every task starts fresh.** Claude hands each task to a small helper (the `glide-operator` agent) that sees only that task and answers in one line. The main conversation grew by 431 tokens for a whole task, so a long session does not get more expensive as it goes.
- **Claude reads the screen as short text**, only when a task needs it, and gets a few words back from each step.

The session `start.sh` opens has no shell and no file tools, so nothing read from a screen can make it touch your files. The four Glide tools run without a prompt each time. Glide itself still stops and asks before anything risky.

Claude Code will show a warning about development channels the first time: that flag is what lets spoken requests reach Claude. See [plugin/README.md](../plugin/README.md) to load the plugin into your usual setup instead.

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

Settings, Thinks with, Connected AI, "Claude, on your Claude plan". Glide then asks Claude through the Claude Code command already signed in on this Mac, so it runs on your Claude subscription and needs no API key and no terminal window left open.

- **When it is used:** as the API key is: only when a task needs Claude (Hybrid), or for every plan (Connected AI only). Requests that need no thinking ("open Chrome") and saved recipes stay instant either way.
- **What is sent:** your words, the screen as text and the steps already done. Apps marked view-only or blocked are not sent. Nothing of Claude Code's own is loaded with a call: no tools, no settings, no saved session.
- **How fast:** measured on this Mac, 3.2 to 3.7 s for one plan with Claude Sonnet 5.5, against 0.5 to 0.7 s with Qwen4 here. About 1.5 s of each call is Claude Code starting up.
- **Which model:** Sonnet. `planModel` in the settings file takes `haiku` or `opus`. Haiku was not faster here (3.7 to 3.9 s) and missed 2 of 17 overheard-speech cases.
- **What it costs:** no bill per call. It counts against your Claude plan's usage limits like any other Claude Code use.
- **For other people:** each person needs Claude Code installed and signed in to their own plan.

## Safety

These are enforced in code, whatever a model asks for. Each is a switch in the menu under Safety, on by default:

- Ask before sending, deleting, paying or posting. The question is one box with one button that says what it lets happen ("Yes, send it", "Yes, delete it"), and No. Return does nothing in it, so a key meant for the app in front cannot answer; Escape, No, or a minute without an answer mean no. A question about typing shows what will be typed, up to 400 characters. Return or Space on a Send button that has the keyboard counts as clicking it. The same question comes before Return in an app that runs what is typed (a terminal), even with App limits off.
- Ask before typing codes or passwords into messages.
- Never type into password fields.
- Ask before opening a link to a site nobody named. This one starts off: a site you named yourself, or one on the trusted list, opens at once, and for any other the local model is asked one thing, with only your request and the address in front of it: does this request ask for this site? A no means the link is not opened and the planner finds another way. Turn the switch on to be asked yourself instead.
- App limits: apps that run whatever is typed into them (Terminal, iTerm, Warp, Script Editor, Automator, Shortcuts) and password managers are blocked, which means not read, not opened and not pictured. Banking sites are view-only. System Settings is open to Glide except for the Mac's own protections (Firewall, FileVault, Gatekeeper, Lockdown Mode, Remote Login, sharing, automatic login), which wait for your yes. To add a limit of your own, put the app or site in `levels` in the settings file (`ask`, `look` or `blocked`).
- Stop when you use the mouse or keyboard.

Three things have no switch. Glide never buys or pays: a control whose name starts with the order to ("Buy Now", "Pay ₹6,699", "Place your order", "Confirm order", "Donate") is not pressed, no question offers to, and a yes cannot make it. Adding to a cart and going to the checkout page are done; the last click is yours. (To change that, see `Guard.buys` in `Sources/GlideCore/Guard.swift`.) A check that a person is there ("Verify you are human", "I'm not a robot") is never clicked or typed into: Glide says it is yours and waits. And a burst of clicks stops at 20,000.

Some things never ask, whatever words they hold: going to a tab, choosing an option and opening a long title. Return in a search box searches. When you say no, Glide says what did not happen ("Not sent. It stays as typed").

**Always allow.** The question before a send, a post or a delete has a third button, Always allow, and "always allow" can be said instead. It covers that one action in that one app or site ("send in web.whatsapp.com") and is remembered. The menu lists these under Safety, and Ask about these again clears them. It is not offered on the question about codes and passwords, before Return in a terminal, for the Mac's own protections, or for a click made by sight, and nothing makes Glide buy.

Text on the screen is treated as data, never as instructions. Every action is written to the Activity list. The log beside it keeps how long things took and how many characters were typed, and not the words.

Turning a switch off removes that protection for every app. A web page or message can carry text written to trick an assistant, and with the switches off nothing stands between that text and your accounts.

## Settings file

Settings live in the window. The rest is in `config.json`, in `~/Library/Application Support/Glide`. The file holds only what you changed, so a tip or a trusted site added in a later version still reaches you:

| Key | What it does |
|---|---|
| `brain` | `auto`, `local` or `claude` |
| `plannerModel` | the LM Studio name of the planner. Empty means the chat model LM Studio has loaded |
| `grounderModel` | the LM Studio name of the sight model |
| `words` | names to spell your way when they are heard |
| `claudeModel` | the model your Claude API key is used with |
| `localURL` | where LM Studio listens. Must be this Mac |
| `notes` | one line of tips per app or site, given to the planner (shortcuts, search links). Yours are added to the built-in ones, and a tip set to `""` is switched off |
| `trustedHosts` | sites Glide may open without asking |
| `levels` | per app or site: `ask`, `look` or `blocked` |
| `returnSends` | apps and sites where Return sends a message |

Quit and reopen Glide after editing it.

## ChatGPT on your own plan

Settings, Thinks with, Connected AI, "ChatGPT, on your ChatGPT plan". Glide then asks ChatGPT through the Codex command that ships inside the ChatGPT app, signed in as you. Glide holds no key and no token for it.

- **When it is used:** as Claude is: only when a task needs it (Hybrid), or for every plan (Connected AI only).
- **What is sent:** your words, the screen as text, the steps already done and the lines you asked Glide to remember. Apps marked view-only or blocked are not sent.
- **How it is fenced:** the Codex command is a coding agent, and a screen is full of text somebody else wrote. So Glide does three things before it shows that command a screen:
  1. It switches off the command's shell and everything else that acts (apps, plug-ins, browser, computer use), and loads none of your Codex settings, so no tool server of yours comes along.
  2. It throws the answer away if anything but thinking and writing happened while the answer was made.
  3. It runs the command in an empty folder, in Codex's read-only sandbox, which has no network.

  The plan that comes back goes through the same safety rules as a plan made on your Mac.
- **How fast:** 6.1 to 11 s for one plan, measured on this Mac over 94 plans. The middle one took 7.4 to 8.0 s. Most of that is the command starting up. Two faster models were tried on three screens (`gpt-6.2-sol`, `gpt-6.1-terra`) and neither was quicker.
- **How many tokens:** about 14,400 read and 50 to 70 written for one plan, about twice what a Claude plan reads. About 8,000 of those are the command's own, which Glide cannot remove.
- **Which model:** the one the ChatGPT app would use. `chatgptModel` in the settings file takes another name.
- **What it costs:** no bill per call. It counts against your ChatGPT plan's limits, and Glide cannot see how much of a limit is left. When it is reached, ChatGPT says so and when to try again, and Glide shows you its words. On a plan below Pro, about 160 plans in a little over an hour reached it, with a wait of about 40 minutes. So use ChatGPT in Hybrid, where it is asked only for the hard tasks. Connected AI only would spend a small plan in an afternoon.
- **For other people:** each person needs the ChatGPT app installed and signed in to their own plan.
- **Not removed:** if you keep a Codex instruction file (`~/.codex/AGENTS.md`) or Codex skills, the command still loads them with every call. Glide tells the model they do not apply here.

## Memory and disk

Measured on a Mac Studio (M5 Max, 64 GB) on 16 December 2026.

| Setup | Planner | Memory | Disk | Everyday tasks planned right | Suits |
|---|---|---|---|---|---|
| Full | Qwen4 35B, 4-bit | about 37.5 GB (36.1 planner, 1.0 sight model, up to 0.6 app with speech) | planner file plus about 2.3 GB | 45 of 48, median 0.6 s a plan | 48 GB and 64 GB Macs |
| Light | Holo-3.1-4B, 8-bit | about 6.5 GB (5.2 planner, 1.0 sight model, app) | about 6.5 GB | 33 of 48, median 0.44 s a plan | 16 GB Macs. It plans worse and is easier to steer, so use it in Hybrid mode with the safety switches on |
| Connected AI only | none on the Mac | 0.15 to 0.6 GB | about 1.3 GB (speech models) | not measured | any Apple Silicon Mac. Every request uses your Claude or ChatGPT plan |

Glide uses the chat model LM Studio has loaded unless you pick one in the menu under Local model. Pick the mode and the connected AI under Thinks with, or ask: "which model are you using?", "change the model to Claude", "use the local model", "switch to hybrid". Asking for Claude or ChatGPT sends all the thinking there until you ask for something else.

Best hearing adds 4.1 GB on disk. The app itself stays at 0.2 to 0.6 GB; the model's file is mapped on top of that (4.3 GB shown as resident), which the system can take back when memory is short.
