# Beluga

A private voice assistant for the Mac menu bar. You talk, Beluga reacts with an emoji in a little panel that drops from the notch, and then answers out loud in a sentence or two. All models run locally through [Ollama](https://ollama.com), so nothing leaves your Mac.

## Requirements

- macOS 13 or later, with Xcode (Swift 5.9+)
- Ollama running, with:
  - a main model, for example `ollama pull gemma3:12b`
  - a small emotion model, for example `ollama pull gemma3:1b`

## Build and run

```bash
cd app
./scripts/make-app.sh
open build/Beluga.app
```

Run the tests with `swift test` from `app/`.

## Use

1. Click the Beluga icon in the menu bar, then **Start Listening**.
2. Talk. Beluga shows a reaction emoji while you speak, and answers when you finish.
3. Talk over Beluga to interrupt it. After 10 seconds of silence, the conversation ends.

Open **Settings** to choose models, change the pause detection, switch to push to talk, or edit the system instructions.

## More

- [Feature map](docs/feature-map.md): what Beluga does and what is planned.
- [AGENTS.md](AGENTS.md): how the code works, for developers and coding agents.

## License

MIT
