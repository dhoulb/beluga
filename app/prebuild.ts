#!/usr/bin/env bun

// Runs before `bun run build`: make-app.sh bundles whisper.cpp (Parakeet,
// Whisper) from Homebrew into Beluga.app, so the build Mac needs it.

import { execSync } from 'child_process';

const has = (command: string) => {
  try {
    execSync(command, { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
};

if (!has('command -v brew')) {
  console.error('❌ Homebrew is missing. Install it from https://brew.sh, then run bun run build again.');
  process.exit(1);
}

if (has('brew list whisper-cpp')) {
  console.log('✅ whisper.cpp is installed');
} else {
  console.log('📦 Installing whisper.cpp (brew install whisper-cpp) ...');
  execSync('brew install whisper-cpp', { stdio: 'inherit' });
}
