# Architecture

Three targets, each depending only on the ones above it.

| Target | Contains | Can be tested without a Mac session |
|---|---|---|
| `HandsaloudCore` | Agent, OpenRouter client, safety rules, parsing | Yes |
| `HandsaloudMac` | Accessibility, screen capture, input, speech | No |
| `HandsaloudApp` | Orb, light trail, windows | Images, with `make render` |

## One request, start to finish

1. `SpeechInput` recognises speech. While you are still talking, `AppModel`
   already asks `MacDesktop` for a view of the screen.
2. `InstantCommand` handles short commands without a model.
3. Otherwise `Agent.run` sends the request, the numbered controls and a
   screenshot to the model through `OpenRouterClient`.
4. Text streams back and is spoken sentence by sentence.
5. Tool calls become `Action` values. For each one the agent finds the live
   control, asks `SafetyGate`, asks you if needed, and then acts.
6. The agent waits for the screen to settle, looks again and continues until the
   model replies without a tool call.

## Rules worth knowing before you change something

**The conversation only grows.** `Agent.messages` is append-only within a task.
Editing earlier messages breaks prompt caching, and some models reject it.
A new task starts clean, with a short text recap.

**The gate judges the real control.** `LiveTarget` comes from the system right
before an action. Never pass the model's own description to `SafetyGate`. After a
question, the target is read again, and the approval is void if it changed.

**Screen text is untrusted.** It is stripped of line breaks and markup in
`ScreenState.clean` and wrapped in `<screen>`, so a web page cannot pretend to
be you.

**Synthetic input is tagged.** `SyntheticInput.tag` marks every event Handsaloud
creates. Its own windows drop those events, and `TakeoverMonitor` uses the tag to
tell your mouse from its own.

**The orb must not be in the way.** `MacDesktop` calls `clearWay` before it
touches a position, and the orb moves aside. Click-through windows are listed in
`OverlayWindows`, so hit testing can look past them.

**Audio callbacks are not on the main thread.** They are created in `nonisolated`
functions for that reason. Keep it that way.

**One task touches the screen at a time.** The early look and a stopped task may still be
ending, so `AppModel.run` waits for both before the next one sets its limits.

## Where a task may work

`WorkScope` says where (`front` or `background`) and, in private mode, which app. It is fixed
when a task starts. `MacDesktop.begin` binds reading and pictures to it, and `SafetyGate`
checks every control against it again. In the background, `AccessibilityReader` presses
controls and types through Accessibility, and `InputController` sends keys to that process
only. What cannot be done that way throws, so the model hears about it.

## The live view

`LiveScreen` keeps one `SCStream` at up to 10 frames a second. macOS sends a frame only when
something changed and says which part, so waiting for the screen to settle costs no extra
pictures. A change of more than 8% of the view is kept as a small picture, three at most. The
stream ends six seconds after a task.

## Memory, taught tasks and schedules

`Librarian` holds the three books in `Library` and saves them through `Vault`. The agent sees
them only as `Helper`. `Agent.said` collects the person's own words, and `Words.isGrounded`
decides whether something may be kept without a question.

`RoutineWatcher` turns clicks and keys into events and `RoutineRecorder` turns those into steps.
`Agent.play` runs each step through `execute`, like any other action, and returns the
place where the screen was different, so the model can go on from there.

One sleeping task waits for the next schedule. It is set again after sleep, a clock change and unlocking.

## Other AI tools

`Handsaloud --mcp` is a small process that another program starts. `ToolProtocol` speaks the
Model Context Protocol (2026-07-28, and the older handshake), `ToolBridge` passes requests over
a Unix socket, and `ToolHost` receives them in the app. The app asks the person, runs the
agent with the source `.tool`, and returns the last reply. That source gets no `Helper`.

## The orb

`OrbShader` is one Metal source string, compiled at launch, so `swift build`
needs no asset step. It has three passes:

1. The sphere, rings and particles, in high dynamic range.
2. Two blurs at a quarter of the size, for the glow.
3. A blend that keeps the surroundings transparent.

`OrbRenderer` eases every value towards the current `OrbLook`, so a state never
jumps. `SoundMeter` supplies four numbers from the microphone or from
Handsaloud's own voice. Its own sentences are measured before they play, because
a tap on the engine only reports ten times a second. `OrbImpact` gives the orb
weight: each syllable strikes a spring, sends a shockwave and raises spikes. With
Reduce Motion there are no strikes. The orb pauses when it is not visible.

## Sleeping and waking

`OrbPanelController.settle` decides. The orb is awake while there is work, speech,
a question or typing, and sleeps a few seconds after the last words. Asleep, it
draws at 15 frames a second.

With `HANDSALOUD_SLEEP_PLACE=notch` it rests beside the camera instead. The notch has
no pixels, so `NotchHome` draws a black wing that continues its outline, in a window
of its own under the orb. Without a notch, `rest` falls back to the floating place.

## Waiting for its name

`SpeechInput.standBy` keeps the microphone open. `WakeGate` measures loudness and
starts recognition only when somebody speaks, with the second before it, so the
first word is whole. `WakePhrase` finds the name in the text. The same recording
then continues as the request, so nobody has to pause after the name. Recognition
is always on the device here; languages that need a server cannot wake by voice.
A name can be anything. Recognisers write unusual names as whatever they sound
like, so `NameLesson` collects those spellings from a few calls and `WakePhrase`
matches them too. Everyday words are refused. Lessons listen through the same
`WakeGate`, so what is learned is what will be heard. macOS runs one on-device recognition at a time, so test recordings one by one.

## Conversation

After a reply `AppModel` calls `SpeechInput.standBy` with `isOpen`, which takes any
speech as a request. Words heard this way are marked as overheard, and the model
answers `…` when they were not meant for it. After three of those in a row only
the name counts, so a television does not cost money. Nothing but the person
ends a conversation, except locking the Mac.

While it speaks, `standBy` also gets the words that are being said. macOS removes most of the
echo, and `EchoFilter` compares what is left with those words. Only words that are clearly
somebody else's get through, and never as a yes to a question.

## Speed

Requests ask OpenRouter for the provider with the lowest latency. Every step
writes its durations to the log, without any content:

`/usr/bin/log show --last 10m --predicate 'subsystem == "Handsaloud"'`

## Threads

The agent runs away from the main thread. Keyboard layout calls (`TIS…`) must run on
it, or macOS stops the app, so `InputController.keyCode` belongs to the main actor.
`HandsaloudMacTests` guards this.

## Interface

`Controls.swift` holds every button, field and switch. They read `\.light`, the
colour of the orb, so nothing else needs to know the current state. Do not mix in
stock controls.

## Trying things

| Command | Use |
|---|---|
| `make test` | All logic, with a scripted model and a pretend desktop |
| `make check` | Capture, private mode, live view, schedules and the tool connection, with a practice window |
| `make dmg` | The download, for both kinds of Mac |
| `make render` | Every state and window, as images in `build/images` |
| `make mock` | A local stand-in for OpenRouter, free of charge |
