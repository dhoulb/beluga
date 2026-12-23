# Beluga

A private voice assistant for the Mac menu bar. You talk, Beluga reacts with an emoji in a little panel that drops from the notch, and then answers out loud in a sentence or two. All models run locally through [llama.cpp](https://github.com/ggml-org/llama.cpp), [Ollama](https://ollama.com) or [LiteRT](https://developers.google.com/edge/litert), so nothing leaves your Mac.

## Requirements

- macOS 13 or later, with Xcode (Swift 5.9+) to build it
- A runner: llama.cpp, Ollama or LiteRT. Beluga can install llama.cpp or LiteRT for you from its **Models** window.
- A Brain model (Gemma 4 is recommended). Download it from the **Models** window.

## Build and run

```bash
cd app
./scripts/make-app.sh
open build/Beluga.app
```

Run the tests with `swift test` from `app/`.

## Use

1. The first time, Beluga opens its **Models** window. Pick a runner and download the models it recommends.
2. Press **Cmd+Shift+V** (or click the menu bar icon, then **Start Listening**) and talk.
   - **Toggle** (default): press again to send.
   - **Push to talk**: hold the hotkey while you speak, release to send.
3. With **Respond automatically** on, Beluga reacts with an emoji while you talk, answers when it hears a question or request, and keeps listening for a follow-up. Press the hotkey to interrupt.

**Models** sets the runner and the model for listening, the Brain and the voice. **Settings** has the listening mode, the hotkey, Respond automatically, Respond after pauses and the system instructions.

## More

- [Feature map](docs/feature-map.md): what Beluga does and what is planned.
- [AGENTS.md](AGENTS.md): how the code works, for developers and coding agents.

## License

MIT
