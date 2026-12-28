# Privacy

Handsaloud has no server, account, analytics or crash reporting.

| What | Where it goes | When |
|---|---|---|
| Your request, as text | OpenRouter and the model you chose | Each request that needs a model |
| Names and values of controls in the front window, and nearby text | The same | Each step |
| A screenshot of the display you are working on | The same | First step, and when needed |
| With the live view, up to three smaller pictures of what changed | The same | Each step. The view itself stays on the Mac, in memory, and stops a few seconds after the task |
| Notes from memory that fit your request, your usual apps, and the names of your taught tasks and schedules | The same | Each request that needs a model, except in private mode and for other programs. Memory can be turned off |
| The steps of a taught task | The same, but only if the screen has changed or you ask for something different | When it runs |
| The result of a request from another AI tool, in a sentence or two | That program | Only if you turned this on and allowed the request |
| Sound while it waits for its name, if you turn that on | Stays on the Mac, always. The last second is kept in memory and then forgotten | Until you say the name |
| A name you teach it | Only the way it was written down is saved, in your settings file. No recording is kept | Until you teach it again or remove the name |
| Your voice | Stays on the Mac if the language supports it. Otherwise Apple's speech servers | While listening. In a conversation that is until you say "go to sleep", and what is said nearby can reach the model as text |
| Spoken replies, as text | OpenRouter and the voice provider you chose. With the Mac voice, nowhere | While speaking |

Handsaloud's own windows, the password managers it knows and the contents of password
fields read from the accessibility tree are left out. Anything else visible on that display can be in a
screenshot, so close what you do not want to share.

Requests ask OpenRouter to use only providers that do not collect data for
training. You can also require zero data retention in Settings. How each provider
handles data is up to its own policy.

In private mode the pictures and names come from the chosen app only, and nothing said
before is sent along.

These files are saved in `~/Library/Application Support/Handsaloud`, readable only by your
user account. They are not encrypted beyond what FileVault does for the whole disk.

| File | Holds |
|---|---|
| `.env` | Your settings and your key |
| `memory.json` | What it remembers. Things that look like passwords, codes or card numbers are refused |
| `tasks.json` | The steps of taught tasks, including what you typed. Password fields, terminals, card numbers and text that looks like a key are left out |
| `schedules.json` | What runs when, and how it last went |

Everything in the last three can be seen and deleted in Settings. The activity list is
kept in memory and disappears when you quit.
