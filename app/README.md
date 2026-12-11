# Voice Assistant macOS Application

Ambient menubar voice to LLM to voice for your Mac

A local voice assistant with menu bar interface that provides voice-to-text-to-LLM-to-text functionality.

## Features

✅ Menu Bar Interface with status indicator (grey/not listening, green/active)  
✅ Toggle listening state via click or global hotkey  
✅ Settings panel with engine selection dropdowns  
✅ Support for multiple engines (STT, LLM, TTS)  
✅ Configurable pause detection and listening modes  

## Architecture

This is a Swift package that builds a native macOS application using:
- **Swift Package Manager** for building
- **AppKit** for menu bar integration
- **AVFoundation** for audio processing  
- **SwiftUI** for user interface components

## Build Instructions

### Prerequisites
- macOS 12 or later
- Xcode installed with Command Line Tools
- Swift 5.9+ (comes with Xcode)
- Optional: Bun for script-based builds

### Building

#### Using Swift Package Manager:
```bash
cd /Users/dhoulb/Repos/beluga/app
swift build
```

#### Using Bun Script:
```bash
cd /Users/dhoulb/Repos/beluga/app
bun run build
```

#### For Release Build:
```bash
swift build -c release
```

### Running

To test the application:
```bash
swift run
```

## Project Structure

```
beluga/app/
├── Package.swift              # Swift package manifest
├── Sources/
│   ├── App/                   # Main application entry point
│   │   └── main.swift         # Entry point with menu bar integration
│   └── Library/               # Core logic and models  
│       ├── VoiceAssistantModel.swift  # Data model
│       ├── AudioManager.swift         # Audio handling
│       └── VoiceAssistantView.swift   # SwiftUI views
├── Resources/                 # Assets (bubbles.png icon)
└── AGENTS.md                  # Agent documentation
```

## Engine Support

### Speech-to-Text (STT):
- macOS built-in speech recognition (`mac_builtin`)
- whisper_cpp (local implementation)
- lfm3-audio (Ollama model)

### Large Language Models (LLM):
- ollama_llama3  
- ollama_mistral
- qwen3-coder:30b

### Text-to-Speech (TTS):
- macOS built-in speech synthesis (`mac_builtin`)
- phonon (Ollama model)
- lfm3-omni (Ollama model)

## Next Steps for Full Implementation

1. Add actual audio processing pipeline
2. Implement global hotkey functionality  
3. Connect to Ollama engines
4. Add proper settings persistence
5. Package as .app bundle for distribution

## License

MIT