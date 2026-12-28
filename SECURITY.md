# Security

## Reporting a problem

Please report vulnerabilities privately, using **Report a vulnerability** on the
Security tab of this repository. Do not open a public issue. Include the steps,
the app you were in and the model you used, and leave out private screenshots and
keys.

Good reports include any way to make Handsaloud:

- take a risky step without asking
- approve its own request
- follow instructions found on the screen
- type into a password field
- see or use another app in private mode
- remember or schedule something you did not agree to
- do what another program asks without your yes
- send the API key anywhere except the configured server

## What it defends against

| Risk | Defence |
|---|---|
| Text on the screen gives orders | It is labelled as untrusted, and risky steps still need your answer |
| The model describes a button falsely | The label is read from the system |
| The screen changes while you decide | The target is read again, and the approval is dropped if it changed |
| Handsaloud clicks its own Allow button | Its windows ignore input it created |
| The key leaks | Sent only to the configured server over https. Never logged. The file is readable only by you |
| A page plants a memory or a schedule | What you did not say yourself needs your yes. A schedule always does |
| Another program misuses the connection | Off by default. A socket only your user account can open, no network port. Each request is shown and needs a yes, with a limit and a pause after a no. It gets no memory and no pictures |
| Its own voice answers a question | The echo is removed, the words are compared, and a yes counts only after the question has ended |
| Passwords are seen | Known password managers are not used, read or photographed, and password fields are left out |
| Private mode leaks | Limited twice: in what is read and in what may be used. Shortcuts that belong to macOS, such as Spotlight, are refused. If the app cannot be found, nothing is read |
| A task runs away | Step and spending limits, and three ways to stop |

## What it cannot prevent

A harmful control with a harmless name, a mistaken click on something reversible,
or a model that misreads the screen. The app has broad access to your Mac by
design, so any program that could alter it would inherit that access. Install only
builds you made yourself or trust.

Another program that runs under your user account can connect when you allow other AI tools.
It chooses the name it shows, so read the request and not only the name.
