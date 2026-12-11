# Agents

This project implements a voice assistant application that functions as an ambient menubar agent for macOS. The agent operates by listening to voice input, processing it through various AI engines, and providing audio responses.

## Core Functionality

The voice assistant acts as a persistent menubar agent that:
- Listens for voice commands via microphone input
- Converts speech-to-text using available STT engines
- Processes text through LLM engines 
- Converts responses back to speech using TTS engines
- Provides status feedback through the menu bar interface

## Supported Engines

### Speech-to-Text (STT)
- macOS built-in speech recognition (`mac_builtin`)
- whisper_cpp (local implementation)
- lfm3-audio (Ollama model)

### Large Language Models (LLM)
- ollama_llama3  
- ollama_mistral
- qwen3-coder:30b

### Text-to-Speech (TTS)
- macOS built-in speech synthesis (`mac_builtin`)
- phonon (Ollama model)
- lfm3-omni (Ollama model)

## Agent Configuration

The agent can be configured through:
- Listening state (manual or automatic)
- Pause detection sensitivity
- Global hotkey for activation
- Engine selection for each component (STT, LLM, TTS)

## Usage

1. Install the application via Xcode or Swift Package Manager
2. Configure preferred engines in settings panel
3. Use global hotkey or click menu bar icon to activate
4. Speak your command
5. Receive audio response through system speakers