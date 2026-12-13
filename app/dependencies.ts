// Every external tool Beluga's build and features need, in one place.
// prebuild.ts installs the missing ones with Homebrew before `bun run build`;
// update.ts (`bun run update`) upgrades them and moves the pins.
// Xcode (swift, codesign) and Bun itself are not installed by Homebrew here.

export type Dependency = {
  /** Homebrew formula. */
  formula: string;
  /** What Beluga uses it for. */
  why: string;
  /** For bundled tools: the file and variable that pin the version. */
  pin?: { file: string; variable: string; versionFrom: (prefix: string) => string | undefined };
};

import { realpathSync } from 'fs';

export const dependencies: Dependency[] = [
  {
    formula: 'whisper-cpp',
    why: 'Parakeet and Whisper listening. make-app.sh bundles it into Beluga.app',
    pin: {
      file: 'scripts/make-app.sh',
      variable: 'WHISPER_CPP_VERSION',
      // libwhisper.1.9.6.dylib → 1.9.6
      versionFrom: (prefix) =>
        realpathSync(`${prefix}/lib/libwhisper.dylib`).match(/libwhisper\.(\d+\.\d+\.\d+)\.dylib$/)?.[1],
    },
  },
  {
    formula: 'llama.cpp',
    why: 'The default runner (llama-server) and the Kokoro voice. Not bundled: Beluga uses this copy, or installs its own when it is missing or too old',
  },
];
