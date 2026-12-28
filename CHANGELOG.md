# Changelog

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
