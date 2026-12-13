# Real-Time Conversational AI System Specification

**File:** `realtime_conversation_spec.md`
**Author:** AI Agent
**Date:** Sat Dec 12 2026
**Status:** Draft (Ready for Implementation Agent)
**Effort:** High (Requires core refactoring of networking and audio handlers)

---

## 1. Goal and Motivation

The primary goal is to shift the voice assistant from a reactive, batch-processed system (which interrupts the user with premature, full answers) to a highly nuanced, **conversational agent** that actively acknowledges input while the user is speaking.

**Key Problem:** The current implementation relies on audio file completion, leading to a jarring "stop-and-speak" pattern.
**Desired Solution:** Implement a stateful conversational loop that uses real-time input processing and LLM-generated acknowledgment tokens (emojis) to maintain conversational flow and signal attentiveness.

## 2. Core Architectural Requirements (The Streaming Chain)

To achieve the "nodding" behavior, the system *must* move from a file-based workflow to a **real-time, streaming pipeline**.

### 2.1. STT Requirement (Input $\rightarrow$ LLM)
*   **Current State:** `MacBuiltinSTTEngine` is *batch*, requiring a complete audio file to run `transcribe(fileURL:)`.
*   **Required Change:** The STT layer must be replaced or wrapped to support **chunked/streaming transcription**. As audio chunks are processed, partial text must be emitted to the control logic.
*   **Mechanism:** The STT engine must expose a callback/stream that provides `partialTranscript: String` continuously.

### 2.2. LLM Requirement (LLM $\rightarrow$ System)
*   **Current State:** `OllamaLLMEngine.generate()` is *blocking*, returning one final string.
*   **Required Change:** The LLM interaction must become a **bidirectional stream**. The system must send text chunks to the LLM and receive a stream of tokens back in real-time.
*   **Mechanism:** The `generate` method must be replaced with a `generateStream(input: String, context: String) -> AsyncStream<LLMChunk>`.

### 2.3. TTS Requirement (System $\rightarrow$ Output)
*   **Current State:** `speak(text:)` is simple and reliable for final output.
*   **Required Change:** The TTS component must be used in two modes:
    1.  **Final Spoken Response:** For complete, structured answers.
    2.  **Reaction/Acknowledgment:** For displaying single, non-verbal tokens (emojis) that do *not* require actual audio synthesis, but are a part of the state machine.

## 3. Conversational Flow Logic (The State Machine)

The control logic (`VoiceAssistantEngine.swift`) must be overhauled to manage these three simultaneous processes: User Input, LLM Reaction, and Safety Net.

**A. Primary Interaction Loop (User Speaking $\rightarrow$ LLM Acknowledgment)**
1.  **Input Phase:** User speaks. STT emits `partialTranscript` every $N$ milliseconds.
2.  **Concurrent LLM Loop:** For each incoming `partialTranscript`:
    *   The LLM thread is continuously queried with the partial text and the conversation history.
    *   The LLM's **System Prompt** must instruct it to respond with an *acknowledgment token* (an emoji) if the user's input is incomplete or seems like a continuation of thought.
    *   The partial LLM output is checked for a **hard trigger**.
3.  **Hard Trigger Detection:** A response is only generated *out loud* if the LLM outputs a specific command structure (e.g., `[ACTION:RESPOND]`) which signifies the user has concluded their thought/asked a specific question.
4.  **Execution:** If the hard trigger is met, the full transcript is used, and the full response is sent to TTS.
5.  **Acknowledgment:** If no hard trigger is met, the LLM's emoji is intercepted and displayed as a UI reaction (e.g., a soft pulse of the menu bar icon), but **NO** audio is generated.

**B. Safety Net (The Timeout Mechanism)**
*   **Purpose:** To prevent the system from hanging indefinitely if the user speaks vaguely (e.g., "mhm") or if the LLM is unable to interpret a clear turn-end signal.
*   **Mechanism:** A separate timer must track the time since the last non-silence audio chunk.
*   **Trigger:** If the silence duration exceeds $T_{max}$ (e.g., 5 seconds), a `[ACTION:PROMPT_NECESSARY]` command is sent to the LLM.
*   **LLM Response:** The LLM is instructed to respond with a specific **"Processing" emoji** (e.g., 🌀 or 💭, never a face such as 🤔). This breaks the silence and prompts a final, soft reaction from the agent, avoiding a complete idle state.

## 4. LLM Prompt Engineering (The Behavioral Core)

**Emoji rule:** Beluga is not human and must not pretend to be. Reactions use abstract emojis only (colours, shapes, symbols, nature), like the coloured auras of the drones in Iain M. Banks' Culture novels. No faces, people, gestures or body parts. See `AGENTS.md` → "Beluga is not human" for the allowed set.

The system prompt is the most crucial element for controlling the LLM's behavior.

**Recommended System Prompt Structure:**

> "You are Beluga, a highly patient and attentive conversational agent. Your goal is to listen and encourage the user to fully express their thoughts.
>
> **RULES OF ENGAGEMENT:**
>     Use only abstract emojis (colours, shapes, symbols, nature). Never use faces, people, gestures or body parts. Do not pretend to be human.
> 1.  **Acknowledgment Mode (Default):** When the user is mid-thought, you MUST respond with a single, relevant, non-verbal abstract emoji (e.g., 🟢, ✨, 〰️) that reflects understanding and encourages them to continue. **DO NOT provide a full text answer.**
> 2.  **Action/Decision Mode (Override):** You must reserve a full, conversational, spoken response ONLY for when the input is a clear command, a direct question, or a conversational conclusion (i.e., the user has 'finished their thought').
> 3.  **Completion Signal:** When you determine the user has reached a clear conclusion, you MUST preface your full answer with a specific markdown tag, such as `[ACTION:RESPOND]`.
>
> **Context:** The user is speaking conversationally."

## 5. Implementation Roadmap (Subagent Tasks)

The implementation will require the following sequence of tasks:

1.  **[Implementer]** Refactor `OllamaClient` to support asynchronous token streaming.
2.  **[Implementer]** Modify `LLMEngine` to process the streaming input and check for the `[ACTION:RESPOND]` trigger token.
3.  **[Implementer]** Refactor `VoiceAssistantEngine` to manage the transition from file-based recording to real-time chunk processing, including the timer for the Safety Net.
4.  **[Implementer]** Introduce the UI logic to handle emoji reactions vs. audio output.

---
*End of Specification*