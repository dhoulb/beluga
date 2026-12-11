import Foundation
import AVFoundation

// MARK: - Audio Management

/// Handles audio capture and playback for the voice assistant
class AudioManager {
    private var audioRecorder: AVAudioRecorder?
    private var audioPlayer: AVAudioPlayer?
    
    // MARK: - Audio Recording
    
    /// Start recording audio
    func startRecording() -> Bool {
        // Setup audio session
        let audioSession = AVAudioSession.sharedInstance
        do {
            try audioSession.setCategory(.record, mode: .default)
            try audioSession.setActive(true)
            
            // Setup recording
            let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let audioFileURL = documentsPath.appendingPathComponent("recording.caf")
            
            let settings = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ] as [String : Any]
            
            audioRecorder = try AVAudioRecorder(url: audioFileURL, settings: settings)
            audioRecorder?.record()
            
            return true
        } catch {
            print("Error starting recording: \(error)")
            return false
        }
    }
    
    /// Stop recording audio
    func stopRecording() -> URL? {
        audioRecorder?.stop()
        
        // Return the recorded file URL
        return audioRecorder?.url
    }
    
    // MARK: - Audio Playback
    
    /// Play audio from a URL
    func playAudio(from url: URL) -> Bool {
        do {
            audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer?.play()
            return true
        } catch {
            print("Error playing audio: \(error)")
            return false
        }
    }
    
    /// Stop audio playback
    func stopPlayback() {
        audioPlayer?.stop()
    }
}