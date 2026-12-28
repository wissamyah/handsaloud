# Plan for 0.2

Nine features, built as one system. Safety rules and speed come before convenience.

## Decisions

| Feature | How | Why |
|---|---|---|
| Work in the background | `WorkScope` binds a task to one app. Controls are used through Accessibility, and keys are sent to that app only | The pointer and the front app stay yours. What an app cannot do from behind is refused, never faked |
| Private mode | The same scope, limited to one app. Enforced in the Mac layer (what is read) and in `SafetyGate` (what is used) | Two independent checks. Fails closed when the app cannot be found |
| Live screen | One `SCStream` on the Mac while a request runs. The model gets the moments that changed | OpenRouter has no live video session, and most models take pictures only. Streaming everything would cost more and share more |
| Interrupt by talking | Echo cancellation from macOS, then a check of the words against what is being said | Either one alone lets it interrupt itself. Its own voice can never answer "yes" |
| Memory | Short notes in a file only you can read. Saved without a question only when the words came from you | A web page must not be able to plant a memory |
| Taught tasks | Your clicks are saved as control names, not positions. Replay needs no model, and hands over to the model when something moved | Fast and free when nothing changed, flexible when it did |
| Schedules | One timer for the next task, nothing while the Mac is locked. Creating one always asks | Something that runs by itself deserves a yes |
| Other AI tools | An MCP server over standard input, joined to the app by a private socket. Off until you turn it on | No network port. Every request is shown to you first |
| Download | A disk image for Apple silicon and Intel, with a checksum. A workflow notarizes when a Developer ID is present | A development certificate would put a personal name in a public file |

## Rules for all of them

- Every action goes through `Agent.execute` and `SafetyGate`: from the model, a taught task, a schedule or another tool.
- Nothing new polls. Timers fire once, and the stream runs only while it is needed.
- Files hold no secrets, are written whole, and are readable only by you.
- Anything that costs more or shares more is off until you turn it on. Memory is the exception,
  because it holds only what you tell it and which apps you use. Every line can be seen and deleted.
