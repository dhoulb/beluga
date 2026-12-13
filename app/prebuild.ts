#!/usr/bin/env bun

// Runs before `bun run build`: installs every missing dependency (see
// dependencies.ts) with Homebrew. Never upgrades, so builds stay pinned.

import { execSync } from 'child_process';
import { dependencies } from './dependencies';

const has = (command: string) => {
  try {
    execSync(command, { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
};

if (!has('command -v swift')) {
  console.error('❌ Swift is missing. Install Xcode from the App Store, then run bun run build again.');
  process.exit(1);
}
if (!has('command -v brew')) {
  console.error('❌ Homebrew is missing. Install it from https://brew.sh, then run bun run build again.');
  process.exit(1);
}

for (const dependency of dependencies) {
  if (has(`brew list ${dependency.formula}`)) {
    console.log(`✅ ${dependency.formula} is installed`);
  } else {
    console.log(`📦 Installing ${dependency.formula} (${dependency.why}) ...`);
    execSync(`brew install ${dependency.formula}`, { stdio: 'inherit' });
  }
}
