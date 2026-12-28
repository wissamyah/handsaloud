# Changelog

## 0.3.0

Conversations without waiting, fewer freezes, and stricter safety rules.

### Conversation

- One microphone stays open for a whole conversation, with its own voice filtered out, so you can speak as soon as it has finished, or before
- It answers sooner after you stop talking, and waits longer when your sentence is not finished
- After "go to sleep" only its name wakes it. Before, any words could
- Answering its question starts a conversation, so the next request needs no name
- Speaking during a watch ends the watch, instead of waiting for it
- With the notch chosen and subtitles off, the orb stays there while you talk and it works, and comes out only to show you something

### Doing things

- "Show me my desktop" and "bring back my windows" work at once, also in the background
- In the background it asks to come forward when you want to see something, instead of saying that it cannot
- Quick start: a small, fast model can begin each task and hand over when it gets hard. Off by default
- One connection for the model and the voice, and a dropped one is replaced without a word

### Reliability

- It no longer goes deaf after a reply, when macOS changes the microphone in that moment
- A microphone that is gone for longer is found again, without a restart
- A request that gets stuck in macOS no longer blocks the ones after it, and Stop works at once
- A model that stays silent is asked once more and then given up on
- Speakers that vanish and a voice that does not answer no longer leave it "speaking" without a sound
- Changing a setting can no longer cost you the others when the file is damaged or the disk is full
- The orb draws less while it waits in the notch, and the speakers are let go after a reply

### Safety

- Known password managers are never read or photographed. Before, they were only never used
- It asks before pressing a button in a terminal, and before typing in the terminal of a code editor
- It asks before deleting from a list, and before pressing Return when the highlighted button is a risky one
- It asks before entering very long or unusual addresses in a browser, as it already did before opening them
- Web apps in the Dock and more messengers ask before sending
- Keys are judged by where they really go, also in panels such as Spotlight
- An approval to send is void if the draft changed while the question was open
- An "okay" said in the room does not approve what another program or a schedule asks for
- The release workflow shows its signing secrets to one step only

## 0.2.0

- Works in the background inside one app, while you keep the mouse and the front app
- Private mode: the AI sees and uses only the app you choose
- Interrupt it by talking. It listens while it speaks and tells your voice from its own
- Memory for preferences, people and usual apps, with every line shown in Settings
- Teach a task by showing it once, then repeat it by name, with changes if you like
- Schedules, once or regularly
- A live view that watches without a break and sends the moments that changed
- Other AI tools can ask it to do something on screen, through the Model Context Protocol
- A download for Apple silicon and Intel, with `make dmg` and a release workflow
- An approval follows a control that moved while the question was open, and is void if it changed
- Terminals ask before almost every key and menu command, not only before typing
- Any long web address asks first, whichever part of it is long
- A question no longer ends in words that count as a yes, and nothing said before it is an answer
- The orb stays where it is during a conversation, and leaves only for longer work in the background
- Its voice fades when you interrupt it, and the model knows that it was interrupted
- A new task waits until the one before it has let go of the screen
- `make check` tries screen capture, private mode, schedules and the tool connection for real

## 0.1.0

The first version.

- Control the Mac by voice or text, with any OpenRouter model that supports
  images and tools
- A Metal orb that reacts to your voice and its own, and reaches for what it uses
- An orb that sleeps at the top of the screen and comes to you when called
- A choice of where it sleeps: floating, or in the notch of a MacBook
- Wakes when you say its name, recognised on the Mac. Choose any name and teach it by saying it
- A conversation that goes on until you say "go to sleep"
- An orb with weight, driven by the exact sound of the voice
- Natural voices, with subtitles you can turn off
- Three modes: Do it, Step by step and Show me
- Safety rules in code, with approval by click or voice
- Instant commands that need no model
- Spending and step limits for each task
