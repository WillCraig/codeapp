# Code App

Bringing desktop-like editing experience to iPad, available on [App Store](https://apps.apple.com/us/app/code-app/id1512938504) and [TestFlight](https://testflight.apple.com/join/EgZ8sE2P).

![Code App Screenshot](https://thebaselab.com/code/clang.png)

## About the repository

This repository contains the source code of the app. We also work on issues, listen to your feedback and publish our development plan here.

## Documentation

See [code.thebaselab.com](https://code.thebaselab.com)

## The Plan

Use [VS Code](https://github.com/microsoft/vscode) as a design template while providing key functionalities with [monaco-editor](https://github.com/microsoft/monaco-editor) and native code:

- Version Control (Git clone, commits, diff editor, push, pull and gutter indicator) ✅
- Embedded terminal (70+ commands available) ✅
- Local web development environment (Node + PHP) ✅
- Built in Python runtime ✅
- C/C++ Runtime with WebAssembly (with clang) ✅
- Local Java (OpenJDK) ✅
- SSH Support ✅
- [LSP](https://microsoft.github.io/language-server-protocol) support (Python & Java) ✅ 

## Building the project

1. `git clone https://github.com/thebaselab/codeapp`
2. `./downloadFrameworks.sh`
3. Open Code.xcodeproj
4. Switch to CodeUI target if you wish to run the app on a simulator
5. Click build

## Live typing test (debug builds)

Debug builds can A/B the editor sync path while typing by hand, with no
rebuild between modes. This needs a Monaco bundle built from the
`codeapp-monaco` repo's `perf/incremental-edits` branch
(`npm run build` there, then copy `monaco-textmate.bundle/` into
`Resources/` here); the toggle calls are no-ops on older bundles.

1. Open any file, tap the `...` menu in the top bar, and use the
   **Live Typing Test** section (debug only).
2. Pick **Incremental (new)** (default: Monaco only signals that the
   text changed and Swift fetches it on demand) or **Legacy full text
   (old)** (Monaco sends the whole document on every keystroke, as
   before). The choice persists in `UserDefaults`
   (`codeapp.debug.syncMode`) and is re-applied whenever the editor
   initialises.
3. Toggle **Show live readout** for a small translucent overlay in the
   editor corner (it does not intercept touches or keys). It shows the
   current mode, keystroke-to-Swift latency and Swift handler time
   (last / p50 / p95 over the last 200 keystrokes), JS listener time,
   slow (>20 ms) rAF frames with the worst gap, and the app memory
   footprint. **Reset stats** clears the counters.
4. **Open test file: 100 KB / 1 MB / 5 MB** generates a deterministic
   Swift-looking file under `LiveTypingTest/` in Documents and opens
   it, so you can type at real speed in a large document in either
   mode and compare the numbers live.

The source code of the built-in languages are hosted on these repositories.
| Language | Repository |
|-----------------|-------------------|
| Python 3.9.2 | [cpython](https://github.com/holzschu/cpython/tree/3.9)|
| Clang 14.0.0 | [llvm-project](https://github.com/holzschu/llvm-project)|
| PHP 8.3.2 | [php-src](https://github.com/bummoblizard/php-src/tree/PHP-8.3.2)|
| Node.js 18.19.0 | [nodejs-mobile](https://github.com/1Conan/nodejs-mobile)|
| OpenJDK 8 | [android-openjdk-build-multiarch](https://github.com/thebaselab/android-openjdk-build-multiarch)|
