# Building the Voice Assistant macOS Application

## Prerequisites

1. **macOS 12 or later** with Xcode installed
2. **Swift Package Manager** (comes with Xcode)
3. **Bun** for scripting (optional but recommended)
4. **Xcode Command Line Tools**

## Build Steps

### Using Swift Package Manager (Basic)
```bash
cd /Users/dhoulb/Repos/beluga/app
swift build
```

### Using Bun Script (Recommended)
First install bun if you haven't:
```bash
# Install bun
curl -fsSL https://bun.sh/install | bash

# Then run the build
cd /Users/dhoulb/Repos/beluga/app
bun run build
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
└── BUILD_INSTRUCTIONS.md      # This file
```

## Running the Application

### For Testing:
```bash
swift run
```

### To Build Distribution:
```bash
swift build -c release
```

## Create Xcode Project (Optional)
```bash
swift package generate-xcodeproj
```

This creates a `.xcodeproj` file that you can open in Xcode for development.

## Required Frameworks

The project automatically links to:
- AppKit (for menu bar integration)
- AVFoundation (for audio processing) 
- SwiftUI (for UI components)

## Assets

You'll need to add a `bubbles.png` icon to the Resources folder for the menu bar icon.

## Next Steps for Full Implementation

1. Add actual audio processing pipeline
2. Implement global hotkey functionality  
3. Connect to Ollama engines
4. Add proper settings persistence
5. Package as .app bundle for distribution

## Troubleshooting

### If you get "No such module" errors:
- Make sure Xcode is installed and up to date
- Run `xcode-select --install` if needed

### If building fails:
- Check that Swift 5.9+ is installed: `swift --version`
- Ensure all source files are properly formatted

## Distribution

To create a distributable .app bundle:
1. Build in Xcode 
2. Right-click the built app in Products folder
3. Select "Show in Finder"
4. Copy to Applications folder or package for distribution
## Checking the UI without clicking

Render the Settings window and each notch overlay state to PNG files, then quit:

```bash
./scripts/make-app.sh
build/Beluga.app/Contents/MacOS/Beluga --snapshot /tmp/beluga-shots
```

This writes `settings.png` and `notch-listening/reaction/thinking/speaking.png`. It needs no screen-recording permission, so agents can use it to iterate on the UI.
