# Real-time conversation spec

Status: Draft, agreed direction with Dave (2026-12-13). Not built yet.

## 1. Goal

Beluga must talk at a natural pace. Today it works as "talk, stop, wait, answer". The new flow:

- Beluga listens while you speak.
- While you are mid-thought, Beluga shows a silent emoji reaction in the menu bar.
- When you finish, Beluga gives a short spoken answer.

Beluga is not human and must not pretend to be. Its reactions are abstract emojis, like the coloured auras of the drones in Iain M. Banks' Culture novels. See `AGENTS.md` → "Beluga is not human".

## 2. Rules

- Use Ollama for all models. Do not write our own inference code. (llama.cpp server can come later behind the same client.)
- Do not stream partial input to the main model. The main model runs one time per turn, on the full transcript.
- Every model call has a system instruction. Each one has a default and the user can edit it in Settings.
- Beluga must work with only the main model installed. Without an emotion model, it uses a silence timeout and shows no reactions.

## 3. Components

| Component | What it does | First version |
| --- | --- | --- |
| Live STT | Gives partial text while you speak | Apple Speech, live buffer recognition with partial results (`SFSpeechAudioBufferRecognitionRequest`, macOS 13) |
| Pause detector | Finds short pauses and long silence | Audio level from `AVAudioEngine` input tap |
| Emotion model | On each short pause: picks a reaction emoji and decides if the turn is over | Small Ollama model, structured output |
| Main model | Answers the full transcript | Selected LLM (`Automatic` by default) |
| TTS | Speaks the answer | `AVSpeechSynthesizer`, one sentence at a time as text arrives |

### 3.1 Emotion model

- Setting: "Emotion model". Default `Automatic`. Automatic picks the first installed match: `gemma3:1b`, then `qwen3.5:0.8b`, then `granite4:1b`. Other small models are allowed. If none is installed, the emotion model is off.
- Call it on each short pause (default 400 ms of silence). Do not call it on every partial. If the user speaks again, cancel the pending call and ignore its result.
- Input: the transcript so far for this turn, plus the last exchange for context.
- Output: Ollama `format` with a JSON schema. Ollama constrains the output to the schema, so the model cannot return a face or extra text:

  ```json
  {
    "type": "object",
    "properties": {
      "turn": { "type": "string", "enum": ["continue", "respond"] },
      "emotion": { "type": "string", "enum": ["🟢", "🔵", "🟣", "🟡", "🟠", "⚪", "✨", "💫", "🌀", "〰️", "💭", "❔", "❕", "🌊", "🌱", "⚡"] }
    },
    "required": ["turn", "emotion"]
  }
  ```

- Options: `temperature: 0`, `num_predict` about 32, `keep_alive` so the model stays loaded, `think: false` for models that think by default (Qwen).
- The code keeps the emoji list in one place and also validates the result. Unknown value → treat as `continue` with 〰️.

### 3.2 Turn flow

1. User starts listening. Live STT and the pause detector start.
2. Short pause → call the emotion model.
   - `continue` → show `emotion` in the menu bar. Keep listening. No audio.
   - `respond` → end the turn (step 4).
3. Long silence (default 2.5 s) → end the turn, whatever the emotion model said. Show 🌀 while the main model works.
4. End of turn: stop STT, send the full transcript to the main model with streaming on. Speak each sentence as soon as it is complete.
5. Barge-in: if the user speaks while Beluga speaks, stop TTS, cancel the main model call, and start a new turn.

The "Pause detection" setting (low, medium, high) sets the short-pause and long-silence times.

### 3.3 Later, if needed

Text loses tone of voice. If the emotion model cuts users off or waits too long, add an audio end-of-turn model such as Smart Turn (`pipecat-ai/smart-turn`) as a second signal. Do not add it in the first version.

## 4. System instructions

Settings has a "System instructions" section with one text box per model: main model and emotion model. Each box shows the default. The user can edit it or add to it. "Reset to default" restores it. Settings persist (`UserDefaults`).

Rules for all prompts:

- Do not tell a model to act human or to claim feelings.
- Keep defaults in one place in code (for example `SystemPrompts.swift`), so tests can check them.

### 4.1 Main model default

```
You are Beluga, a voice assistant. Your answers are spoken aloud.

Unless the user asks for more detail:
- Answer in one or two short sentences.
- State the information, then stop.
- Do not add greetings, filler, follow-up offers or questions back.
- Do not use lists, markdown, emojis or URLs. Write plain words that sound natural when read aloud.

If the user asks for a longer or more detailed answer, give it.

You are not a person. Do not claim to have feelings, a body or personal experiences.
```

### 4.2 Emotion model default

```
You watch a live transcript of a user speaking to Beluga, a voice assistant. The transcript may be incomplete or have errors.

Return two values:

turn:
- "respond" if the user has finished: they asked a question, gave a command or request, or finished a complete statement that expects a reply.
- "continue" if the user is mid-thought: the sentence is unfinished, it ends with a filler word or a connecting word (and, so, but, because, um), or they are clearly still explaining.
- If you are not sure, choose "continue".

emotion: one emoji from the allowed list that reflects the content or mood of what the user said so far:
🟢 agreement, following along
🔵 calm, neutral attention
🟣 curiosity, something unusual
🟡 light, positive, amusing
🟠 concern, difficulty
⚪ quiet, little content yet
✨ interesting idea, excitement
💫 surprise
🌀 complex, processing
〰️ waiting, user still going
💭 reflective, thinking about it
❔ unclear, ambiguous
❕ important, urgent
🌊 calm, flowing story
🌱 new topic, beginning
⚡ fast, energetic

Return only these two values. Do not answer the user.
```

## 5. Code changes (in order)

1. Make the package compile again. Restore the non-streaming `LLMEngine` protocol and `OllamaClient.chat`. Remove the broken `streamChat` code.
2. Add `SystemPrompts.swift` with the defaults above. Add the "System instructions" settings and persist all settings.
3. Add live STT and the pause detector. Keep the current "Stop Listening" button as a manual end of turn.
4. Add the emotion model: Ollama structured output, Automatic selection, menu bar reaction.
5. Stream the main model answer (`/api/chat` with `stream: true`, parsed as JSON lines with `URLSession.bytes(for:)`) and speak sentence by sentence.
6. Add barge-in.
7. Build a small test set of example transcripts with expected `turn` values. Run it against Ollama on a Mac to compare emotion models. Keep unit tests free of network calls.
