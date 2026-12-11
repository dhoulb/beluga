import Foundation
import SwiftUI

// MARK: - Voice Assistant Model

/// Main model for the voice assistant application
class VoiceAssistantModel: ObservableObject {
    @Published var isListening = false
    @Published var currentSTTEngine = "mac_builtin"
    @Published var currentLLMEngine = "ollama_llama3"
    @Published var currentTTSEngine = "mac_builtin"
    @Published var hotkey = "Command+Shift+V"
    @Published var pauseDetection = "medium"
    @Published var listeningMode = "manual"
    
    // Available engines
    let availableSTTEngines = [
        "mac_builtin",
        "whisper_cpp",
        "lfm3-audio"
    ]
    
    let availableLLMEngines = [
        "ollama_llama3",
        "ollama_mistral",
        "qwen3-coder:30b"
    ]
    
    let availableTTSEngines = [
        "mac_builtin",
        "phonon",
        "lfm3-omni"
    ]
    
    // Engine capabilities
    let sttCapabilities = [
        "mac_builtin": "Built-in macOS speech recognition",
        "whisper_cpp": "Local Whisper implementation",
        "lfm3-audio": "Ollama LFM3 audio model"
    ]
    
    let llmCapabilities = [
        "ollama_llama3": "Llama3 via Ollama",
        "ollama_mistral": "Mistral via Ollama", 
        "qwen3-coder:30b": "Qwen3 Coder 30B model"
    ]
    
    let ttsCapabilities = [
        "mac_builtin": "Built-in macOS text-to-speech",
        "phonon": "Ollama Phonon model",
        "lfm3-omni": "Ollama LFM3 Omni model"
    ]
    
    /// Toggle the listening state
    func toggleListening() {
        isListening.toggle()
    }
    
    /// Set STT engine
    func setSTTEngine(_ engine: String) {
        currentSTTEngine = engine
    }
    
    /// Set LLM engine
    func setLLMEngine(_ engine: String) {
        currentLLMEngine = engine
    }
    
    /// Set TTS engine
    func setTTSEngine(_ engine: String) {
        currentTTSEngine = engine
    }
    
    /// Set hotkey
    func setHotkey(_ key: String) {
        hotkey = key
    }
    
    /// Set pause detection sensitivity
    func setPauseDetection(_ level: String) {
        pauseDetection = level
    }
    
    /// Set listening mode
    func setListeningMode(_ mode: String) {
        listeningMode = mode
    }
}