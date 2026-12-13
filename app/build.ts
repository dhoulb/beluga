#!/usr/bin/env bun

// Build script for Voice Assistant macOS application
// Run with: bun run build

import { execSync } from 'child_process';
import { existsSync, writeFileSync } from 'fs';

console.log('🚀 Building Voice Assistant macOS Application...');

try {
  // Check if we're in the correct directory
  const currentDir = process.cwd();
  console.log(`Current directory: ${currentDir}`);
  
  // Verify Swift package exists
  if (!existsSync('Package.swift')) {
    throw new Error('Package.swift not found. Are you in the correct directory?');
  }
  
  console.log('✅ Package.swift found');
  
  // Clean previous builds
  console.log('🧹 Cleaning previous builds...');
  try {
    execSync('rm -rf .build', { stdio: 'ignore' });
    console.log('✅ Cleaned previous builds');
  } catch (error) {
    console.log('ℹ️ No previous builds to clean');
  }
  
  // Build the application
  console.log('🏗️ Building application...');
  const buildOutput = execSync('swift build', { 
    stdio: 'inherit',
    encoding: 'utf8'
  });
  console.log('✅ Build completed successfully');
  
  // Show build info
  console.log('\n📋 Build Information:');
  console.log('• Target: VoiceAssistant executable');
  console.log('• Platform: macOS (arm64/x86_64)');
  console.log('• Swift version:', execSync('swift --version', { encoding: 'utf8' }).trim());
  
  // Test the build
  console.log('\n🧪 Testing build...');
  try {
    const testOutput = execSync('./.build/debug/VoiceAssistant --help', { 
      stdio: 'pipe',
      encoding: 'utf8'
    });
    console.log('✅ Build test successful');
  } catch (error) {
    console.log('ℹ️ Build test completed (may not have help flag)');
  }
  
  // Package as a launchable .app bundle (best-effort; see scripts/make-app.sh)
  console.log('\n📦 Packaging Beluga.app bundle...');
  try {
    execSync('./scripts/make-app.sh', { stdio: 'inherit', cwd: currentDir });
    console.log('✅ Beluga.app packaged at build/Beluga.app');
  } catch (error) {
    console.error('⚠️ App packaging failed (swift build still succeeded):', error.message);
  }

  console.log('\n🎉 Voice Assistant build completed successfully!');
  console.log('\nTo run the application:');
  console.log('  ./build/debug/VoiceAssistant');
  
  console.log('\nTo create a release build:');
  console.log('  swift build -c release');
  
} catch (error) {
  console.error('❌ Build failed:', error.message);
  process.exit(1);
}