<p align="center"><img src="Resources/AppIcon.png" width="120" alt="The Handsaloud icon, a glowing sphere"></p>

<h1 align="center">Handsaloud</h1>

<p align="center"><b>Talk to your Mac, and watch it do the work.</b></p>

<p align="center">
  <a href="https://github.com/wissamyah/handsaloud/releases/latest"><img src="https://img.shields.io/github/v/release/wissamyah/handsaloud?label=release" alt="Latest release"></a>
  <a href="https://github.com/wissamyah/handsaloud/actions/workflows/ci.yml"><img src="https://github.com/wissamyah/handsaloud/actions/workflows/ci.yml/badge.svg" alt="Tests"></a>
  <a href="#get-started"><img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14 or later"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/wissamyah/handsaloud/releases/latest/download/Handsaloud.dmg"><b>Download for Mac</b></a>
  &nbsp;|&nbsp; <a href="#get-started">Get started</a>
  &nbsp;|&nbsp; <a href="#using-it">Using it</a>
  &nbsp;|&nbsp; <a href="#safety">Safety</a>
  &nbsp;|&nbsp; <a href="#privacy">Privacy</a>
</p>

<p align="center"><img src="docs/images/demo.gif" width="860" alt="Someone asks Handsaloud to tell Dana they are running late. A thread of light reaches the message field, the text is typed, Handsaloud asks before sending, and then says it is sent."></p>

<p align="center"><sub>The real panel, drawn by the app, with an example conversation. Waiting times are shortened.</sub></p>

Say what you want in plain words. A glowing orb answers, reaches across the screen with a
thread of light, and clicks, types and opens things for you while you watch.

- **Your key, your model.** It runs on your own [OpenRouter](https://openrouter.ai) key. No
  Handsaloud account, server or tracking.
- **It asks first.** Sending, paying, deleting and other risky steps wait for your yes.
- **Native and small.** A Swift app with no third-party dependencies, under the MIT License.

This is an early version. It works, and it will make mistakes, so watch what it does.

## Get started

You need macOS 14 or later, on Apple silicon or Intel.

1. **[Download Handsaloud.dmg](https://github.com/wissamyah/handsaloud/releases/latest/download/Handsaloud.dmg)**,
   open it and drag Handsaloud onto Applications.
2. **Open it.** The app is not notarized by Apple yet, so the first time macOS says it cannot
   check it. Choose **Done**, open System Settings, Privacy & Security, and choose
   **Open Anyway** near the bottom. You do this once for each version.
3. **Paste your key.** Create one at [OpenRouter](https://openrouter.ai/settings/keys), and give
   it a credit limit there.
4. **Allow four permissions.** The first window explains each one:

   | Permission | Why |
   |---|---|
   | Microphone | To hear you |
   | Speech Recognition | To turn your words into text |
   | Screen Recording | To see what you are looking at |
   | Accessibility | To click, type and read button names |

5. **Press Control-Option-Space** and say "open Safari".

To check the download, compare the output of `shasum -a 256 ~/Downloads/Handsaloud.dmg` with the
`.sha256` file on the [release page](https://github.com/wissamyah/handsaloud/releases/latest).

### Or build it yourself

You need Xcode 16 or later.

```bash
git clone https://github.com/wissamyah/handsaloud.git
cd handsaloud
make install
open /Applications/Handsaloud.app
```

To keep the key and settings in the source folder instead, use `make setup`, paste the key into
`.env`, then `make run`.

## What you can say

- "Open Calendar and move my dentist appointment to Thursday at three."
- "Find the newest PDF in Downloads and rename it to March invoice."
- "What does this error mean?"
- "Reply to Dana that I'm running ten minutes late." It asks before it sends.
- "Show me how to share this window." It points and explains, and clicks nothing.
- "Show me my desktop." Later: "Bring back my windows."
- "Rename these files in the background." You keep the mouse.
- "Every weekday at nine, open my calendar and tell me what's on."
- "Remember that Dana is my dentist."
- "Let me teach you a task called weekly report." Later: "Do weekly report."

Short commands such as "scroll down", "undo", "show me my desktop" or "open Safari" run at once,
without calling a model.

## Using it

The orb sleeps, small and dim, at the top of your screen. Wake it and it glides to
the middle, does the work, then goes back to sleep. Drag it while it sleeps to
give it another resting place, or let it sleep in the notch of a MacBook:
Settings, Orb. In the notch it stays there while you talk and it works, if
subtitles are off. It comes out only to show you something, such as a question.

| To | Do this |
|---|---|
| Call it by name | Turn on "Wake by voice" in the menu bar, then say "Handsaloud, open Calendar". |
| Give it another name | Type any name in Settings, Voice, choose "Teach it", then say the name four times. |
| Wake it and talk | Press Control-Option-Space, or click the orb. It stops when you pause. |
| Push to talk | Hold Control-Option-Space and let go when you finish. |
| Keep talking | Just speak after a reply, without waiting. It listens until you say "go to sleep", and ignores talk between other people. |
| Interrupt it | Say "stop", or just say what you want, while it speaks. |
| Change your mind | Say its name and what you want while it works. |
| Stop | Press Escape twice, say "stop", or move the mouse while it is clicking. |
| Type instead | Choose "Type a request" in the menu bar, or the keyboard under the orb. |
| Hide the words | Turn off Subtitles in the menu bar. Questions and problems still appear. |

The colour of the orb tells you what it is doing: blue is ready, cyan is
listening or speaking, violet is thinking, amber is working, and red needs you.

There are three modes. **Do it** acts and asks before risky steps. **Step by
step** asks before every action. **Show me** never clicks.

## What else it can do

**Work in the background.** Turn it on in Settings, Safety, or say "in the background".
It stays inside one app and leaves the mouse, the keyboard and the front app to you.
It uses the controls an app offers to assistive software, so it cannot drag, and some apps
refuse. Then it asks before it comes to the front.

**Private mode.** Choose one app, and the AI sees and uses nothing else. Every picture
shows only that app. Memory stays out of it too.

**Memory.** It keeps preferences, people and other facts you tell it, and notices which apps
you use most. Everything is listed in Settings, Memory, where you can delete each line.

**Taught tasks.** Show it something once, then say "do" and the name. It finds the controls by
name, so a moved window does not matter, and it needs no model while nothing has changed.
When something has, the model takes over. "Do weekly report, but for May" works too.

**Schedules.** Say when, and confirm once. They run in the background while Handsaloud is open
and your Mac is awake and unlocked. Risky steps still wait for your yes.

**Live view.** Off unless you choose it in Settings, Model. It watches without a break on your Mac
while it works and sends the model the moments that changed, so it notices things that come and go.
OpenRouter has no live video session, so the model gets pictures and not a film.

**Quick start.** Off unless you choose it in Settings, Model. A small, fast model begins each task
and hands over to your main model when it gets hard.

**Other AI tools.** Turn on "Allow other AI tools" in Settings, Tools, and a program such as Claude
Code can ask Handsaloud to do something on screen:

```bash
claude mcp add --scope user handsaloud -- /Applications/Handsaloud.app/Contents/MacOS/Handsaloud --mcp
```

You see each request and allow it or not. The tools are `use_mac`, `mac_status` and `stop_mac`.

## Safety

<p align="center"><img src="docs/images/approval.png" width="720" alt="Handsaloud asking before it sends a message"></p>

An assistant that controls your Mac deserves suspicion, so the rules are in code,
in [`SafetyGate.swift`](Sources/HandsaloudCore/SafetyGate.swift), and not only
in the instructions to the model.

- It asks before sending, posting, paying, deleting, signing or confirming. It
  reads the real label under the pointer, not what the model says is there.
- It always asks before typing or pressing a button in a terminal, and shows the exact text.
- It refuses password fields and card numbers, and neither uses nor looks at the password
  managers it knows.
- It cannot press its own Allow button, and its own voice cannot say yes.
- A taught task, a schedule and another program all face the same questions as you do.
- A web page cannot plant a memory or a schedule. What you did not say yourself needs your yes.
- Every task has a spending limit and a step limit.

**These rules lower the risk. They do not remove it.** Models make mistakes, a web
page can try to mislead one, and a harmful button can have a harmless name. Watch
it work, and do not use it for banking, medical or other critical tasks. See
[SECURITY.md](SECURITY.md).

## Privacy

There is no Handsaloud server, account or telemetry. Your request and a view of
the front window go to OpenRouter and the model you chose. Speech is recognised
on your Mac when the language supports it. With the natural voice, replies are also
sent through OpenRouter to be spoken. Memory, taught tasks and schedules are files on
your Mac that only you can read. Details are in [PRIVACY.md](PRIVACY.md).

## Settings and cost

Change the model, the voice, the wake name and the limits in Settings, beside the orb.
[docs/SETTINGS.md](docs/SETTINGS.md) lists the ones people change first.

What a task costs depends on the model and the number of steps. The app shows the
amount OpenRouter reports, plus an estimate for the natural voice. The voice is billed
by the character and does not count towards the limit for each task. The Mac voice
is free.

## How it works

It reads the names and positions of the controls in the front window and gives
each a number, so the model can say "click 12" instead of guessing at pixels.
A screenshot is added when that helps. After each step it looks again.

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the parts, and
[docs/PLAN.md](docs/PLAN.md) the reasons behind them.

## Known limits

- macOS only.
- Apps that expose no controls, such as many games, rely on screenshots alone
  and are less accurate.
- Interrupting by voice needs a language that is recognised on the Mac. In a loud room or with
  loud speakers it can miss you. The shortcut always works.
- During a conversation macOS filters its voice out of the microphone. That can change how music
  and other sound plays, until a minute and a half of silence or "go to sleep".
- Work in the background depends on the app. Games, drawing apps and some web pages need the front.
- A taught task records clicks and typing, not drags. Password fields, terminals and text that
  looks like a key are left out, but do not count on it for secrets typed elsewhere.
- Anyone near the microphone can call it by name. Teaching a name learns how it
  sounds, not who is speaking. It stops waiting while the Mac is locked.
- Permissions belong to one build. Signed without a certificate, the app needs
  them again after each rebuild.

## Contributing

Ideas, bug reports and pull requests are welcome. Start with
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Handsaloud is an independent project. It is not affiliated with
or endorsed by OpenAI, whose Skydive offers a similar way of working, or by
OpenRouter, Apple or any model provider. Their names belong to their owners.
