#!/usr/bin/env bun

// `bun run update`: upgrades every dependency (see dependencies.ts) with
// Homebrew, then moves each pin to the installed version, so the next build
// bundles it. Builds never upgrade on their own.
// `bun run update --dry-run` changes nothing.

import { execSync } from 'child_process';
import { readFileSync, writeFileSync } from 'fs';
import { dependencies } from './dependencies';

const dryRun = process.argv.includes('--dry-run');
const run = (command: string) => execSync(command, { encoding: 'utf8' }).trim();

for (const { formula, pin } of dependencies) {
  if (dryRun) {
    console.log(`Dry run: would run brew upgrade ${formula}`);
  } else {
    execSync(`brew upgrade ${formula}`, { stdio: 'inherit' });
  }
  if (!pin) continue;

  const version = pin.versionFrom(run(`brew --prefix ${formula}`));
  if (!version) {
    console.error(`❌ Could not read the installed ${formula} version`);
    process.exit(1);
  }
  const pattern = new RegExp(`${pin.variable}="([^"]*)"`);
  const text = readFileSync(pin.file, 'utf8');
  const current = text.match(pattern)?.[1];
  if (current === version) {
    console.log(`✅ ${formula} ${version} is already pinned`);
  } else if (dryRun) {
    console.log(`Dry run: would pin ${formula} ${current} → ${version} in ${pin.file}`);
  } else {
    writeFileSync(pin.file, text.replace(pattern, `${pin.variable}="${version}"`));
    console.log(`✅ Pinned ${formula} ${current} → ${version}. Build, check it works, then commit.`);
  }
}
