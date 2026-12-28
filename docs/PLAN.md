# Handsaloud: product and engineering plan

Handsaloud lets you control a Mac by talking to it. You say what you want, a
luminous orb answers, and it reaches across the screen to do the work while you
watch. It is open source under MIT and uses your own OpenRouter key.

## 1. Goals

| Goal | What it means in practice |
|---|---|
| Fast | Simple commands run locally with no model call. Screen context is captured while you are still talking. Several actions run per model reply. |
| Accurate | Targets are real accessibility elements first and pixels second. |
| Safe | Risky steps are stopped in code, not by a line in a prompt. |
| Private | Speech recognition runs on the Mac when the language supports it. No telemetry. Nothing is stored. |
| Beautiful | One memorable object: an orb that listens, thinks and physically reaches for what it touches. |
| Easy to adopt | No third-party dependencies, one build command, one `.env` file. |

### Not in version 0.1

Windows and Linux, full-duplex speech-to-speech, unattended background runs,
and following fast-moving content such as games.

## 2. Experience

1. Press Control-Option-Space, or click the orb. Hold the keys to push-to-talk.
2. Speak. Your words appear live under the orb.
3. The orb changes colour with its state, then sends a filament of light to each
   control it uses, so you always see what it is about to touch.
4. Anything risky pauses for an answer: click Allow, or say "yes".
5. Press Escape twice, say "stop", or move the mouse to take back control.

Three working modes:

- **Do it**: acts, and asks before risky steps.
- **Step by step**: asks before every action.
- **Show me**: never clicks. It points and explains.

## 3. Design direction

The boldness goes into one place, the orb and its reach. Everything around it is
quiet, native macOS.

- **Signature**: the reach. A filament leaves the orb, lands on the target and
  ripples. "Hands" and "aloud" in one gesture.
- **Colour carries state**, so it is information, not decoration.

| Token | Hex | Meaning |
|---|---|---|
| Arc | `#54D8FF` | Listening |
| Iris | `#8E7CFF` | Thinking |
| Filament | `#FFB454` | Acting |
| Flare | `#FF5C72` | Needs your answer |
| Tide | `#3C6DF0` | Resting |
| Frost | `#EAF4FF` | Text on dark |

- **Type**: San Francisco throughout. Expanded width for the state word,
  standard width for everything else.
- **Motion**: driven by real audio, both your voice and its own. Slows down when
  idle and follows the system Reduce Motion setting.

## 4. Architecture

```
 microphone ──► SpeechInput ──► InstantCommands ──► (local action, no model)
                                     │ no match
                                     ▼
 screen ─► ScreenState ─────────►  Agent  ◄──── OpenRouter (streamed)
 (accessibility + screenshot)        │
                                     ▼
                                SafetyGate ──► approval card or "yes"
                                     ▼
                               Desktop       ──► mouse, keyboard, menus, apps
                                     ▼
                              Orb and reach overlay, SpeechOutput
```

| Module | Responsibility | Depends on |
|---|---|---|
| `HandsaloudCore` | Agent loop, OpenRouter client, safety rules, parsing | Foundation only |
| `HandsaloudMac` | Accessibility, screen capture, input, speech | Core, Apple frameworks |
| `HandsaloudApp` | Orb, overlay, windows, settings | Core, Mac |

Core has no user interface or system access, so the agent and the safety rules
can be tested completely without a key, a screen or permissions.

## 5. Key decisions

1. **Append-only conversations.** Within a task, earlier messages are never
   edited or removed. Some current models reject edited histories, and a stable
   prefix keeps prompt caching effective. A new task starts a fresh conversation
   with a short text recap.
2. **Elements before pixels.** Each control on screen gets a number. The model
   clicks `[12]`, not a guess at coordinates. Pixels are the fallback for
   canvases and unlabelled apps.
3. **Vision when it helps.** The first look includes a screenshot. Later ones do
   only when the accessibility tree is too thin, or the model asks.
4. **The gate reads the real target.** Before a click, the label under the
   pointer is read from the system. The model's own description is not trusted.
5. **It cannot approve itself.** Input made by Handsaloud is tagged and ignored
   by its own windows.
6. **Runtime-compiled shaders**, so a plain `swift build` is enough.
7. **No dependencies**, so MIT covers the whole project.

## 6. Safety rules

| Situation | Behaviour |
|---|---|
| Send, post, pay, buy, delete, sign and similar | Ask first, always |
| Typing in a terminal | Ask first, showing the exact text |
| Password fields, card numbers | Refused |
| Password managers and Keychain Access | Refused |
| Handsaloud's own windows | Refused |
| Links other than http and https | Refused |
| Text found on screen | Treated as data, never as instructions |
| Step or cost limit reached | Stops and says so |

These lower the risk. They do not remove it, and the README says so.

## 7. Delivery

| Phase | Output | Done when |
|---|---|---|
| 1. Core | Client, agent, gate | Unit tests pass with a scripted model |
| 2. Mac layer | Eyes, hands, ears, voice | Builds; pure logic tested |
| 3. Interface | Orb, reach, windows | Rendered images reviewed in every state |
| 4. Project | `.env`, licence, docs, CI | A newcomer can build from the README |
| 5. Packaging | Signed `.app`, icon | App launches and passes a mock-server run |

## 8. Licensing

- Project code: MIT, copyright "Handsaloud contributors".
- No bundled third-party code, fonts or sounds. The icon artwork was made for this
  project with an image model. The menu bar mark and the orb are drawn in code.
- "Skydive" is named only to describe what this is an alternative to.
