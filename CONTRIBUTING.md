# Contributing to ChessLens

Thanks for helping. ChessLens is a small project, so keep things simple.

## Reporting a bug

Open an issue with the bug template. The most useful reports include:

- what you were doing (recording, playing Stockfish, Learn, Mac link),
- iPhone model and iOS version, glasses or iPhone camera,
- for recognition problems: a photo of the board from the camera's angle and the position it should have read (FEN or a description). Only share photos you are happy to make public.

## Making a change

1. Fork, then create a branch from `main`.
2. Run `scripts/fetch-models.sh`, open `ios/ChessLens.xcodeproj`, build **Release** to an iPhone.
3. Keep pull requests focused on one thing and explain what you changed and how you tested it.
4. The app has built-in self-tests: launch it with `-selftest` (results in the app's `Documents/selftest.txt`). Run them before sending a recognition or tracker change.

Good first areas: accuracy on different board and piece sets, VoiceOver accessibility, more opening chapters in Learn, translations.

## Ground rules

- Fair play comes first. Features that give live advice in games against people will not be merged. See [TERMS.md](TERMS.md).
- No telemetry, accounts or servers in the app. Everything stays on the device.
- By contributing you agree that your contribution is licensed under the AGPL-3.0, like the rest of the project.
- New third-party code or models must have a licence compatible with the AGPL-3.0 and be added to [THIRD_PARTY.md](THIRD_PARTY.md).
