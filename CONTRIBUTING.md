# Contributing

Thank you for helping. Small, focused pull requests are the easiest to review.

1. For anything large, open an issue first so we can agree on the direction.
2. Run `make test`, and `make check` if you touched capture, schedules or the tool connection. For visual changes, run `make render` and look at the images.
3. Describe what changes for the person using the app.

## House rules

- **No dependencies.** Apple frameworks only. This keeps the licence and the
  security review simple.
- **Safety changes need tests.** Anything that lets Handsaloud do more without
  asking must come with cases in `SafetyTests` or `ScopeTests`.
- **One bold thing.** The orb and its light trail carry the personality. Keep the
  rest quiet and native. Colour always means a state.
- **Plain words.** Interface text says what happens, in sentence case.
- **Your own work.** Only contribute code, images and sounds you may release
  under MIT.

By contributing, you agree that your work is released under the
[MIT License](LICENSE).
