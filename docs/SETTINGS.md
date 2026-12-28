# Settings

Most settings are in the app: open Settings beside the orb. They are all kept in one
commented file, which [`.env.example`](../.env.example) describes in full.

- The installed app uses `~/Library/Application Support/Handsaloud/.env`.
- A copy you build and run from the source folder uses the `.env` there.

These are the ones people change first:

| Setting | Default | Meaning |
|---|---|---|
| `HANDSALOUD_MODEL` | `openai/gpt-6.1-terra` | Any OpenRouter model with images and tools |
| `HANDSALOUD_QUICK_MODEL` | empty | A small, fast model that begins each task and hands over when it gets hard |
| `HANDSALOUD_PRIORITY` | `false` | Faster replies, for about twice the price |
| `HANDSALOUD_MODE` | `act` | `act`, `step` or `guide` |
| `HANDSALOUD_MAX_COST_PER_TASK` | `0.50` | Dollars. The task stops there. |
| `HANDSALOUD_WAKE` | `false` | Wait for its name through the microphone |
| `HANDSALOUD_WAKE_NAMES` | `Handsaloud` | Names it answers to, separated by commas |
| `HANDSALOUD_WAKE_LEARNED` | empty | Filled in when you teach a name |
| `HANDSALOUD_CONVERSATION` | `true` | Keep listening after each reply |
| `HANDSALOUD_INTERRUPT` | `true` | Listen while it speaks |
| `HANDSALOUD_VISION` | `auto` | `auto`, `always`, `demand` or `live` |
| `HANDSALOUD_WORK_PLACE` | `front` | `front`, or `background` to leave the mouse to you |
| `HANDSALOUD_PRIVATE_APP` | empty | The bundle identifier of the only app it may see and use |
| `HANDSALOUD_MEMORY` | `true` | Remember preferences, people and usual apps |
| `HANDSALOUD_TOOLS` | `false` | Let other AI tools on this Mac ask for things |
| `HANDSALOUD_VOICE` | `cloud` | `cloud` (natural), `system` (Mac voice) or `off` |
| `HANDSALOUD_SLEEP_PLACE` | `floating` | `floating`, or `notch` to rest beside the camera of a MacBook, and stay there while you talk when subtitles are off |
| `HANDSALOUD_SUBTITLES` | `true` | Show what it says beside the orb |
| `HANDSALOUD_LOCALE` | your Mac's | The language you speak |
