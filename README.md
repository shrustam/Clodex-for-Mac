# Clodex for Mac

A menu bar app for macOS that is growing into a voice secretary for Claude and Codex: you talk, it shows what it
hears as subtitles, passes your requests to the right Claude or Codex session and brings their questions back to you
one at a time.

Today it has:

- sign-in with a Claude or ChatGPT subscription and a strength template (economy, standard, premium);
- dictation: the 🎤 key types what you say, recognized on the Mac by a local model (GigaAM, Parakeet and others).

## Build

Needs macOS 15, Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
./run.sh
```

It downloads ONNX Runtime from NuGet (checked by SHA-512), builds the app, puts it into Applications and starts it.
To sign with your Apple team, edit `Local.xcconfig` (made from `Local.xcconfig.example`).

## Local extensions

Code in a `Private/Sources` folder (not in git) is compiled in and registered through `Clodex/Extensions.swift`.

## Contributing

Run `git config core.hooksPath .githooks` once: the hook keeps secrets and local-only files out of commits.

## License

Apache License 2.0, see `LICENSE` and `NOTICE`.
