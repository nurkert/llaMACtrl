# llaMACtrl

[![Tests](https://github.com/nurkert/llaMACtrl/actions/workflows/test.yml/badge.svg)](https://github.com/nurkert/llaMACtrl/actions/workflows/test.yml)
[![Release](https://img.shields.io/github/v/release/nurkert/llaMACtrl)](https://github.com/nurkert/llaMACtrl/releases/latest)

A native macOS app that turns an Apple Silicon Mac into a dedicated local LLM inference server.
It runs [llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server` in router mode and gives it
a window: models, API keys, a live dashboard, and reach over WireGuard.

The name reads "Llama Control"; the Mac is already in it.

![The overview: the loaded model, its numbers, the registered models and the connection details](docs/screenshots/overview.png)

> Status: built for one machine first (Mac mini M5 Pro, 48 GB, macOS 27). It works there every day.
> Paths, some defaults and the interface language (German) still assume that setup; see *Limits*.

## What it does

- **Models** – register GGUF files, set context, parallel slots, draft model (MTP / DFlash),
  n-gram reuse, reasoning default and vision projector per model. One model is in memory at a time;
  a request for another one swaps it in.
- **API keys** – one key per client, created and revoked in the app. The API is OpenAI compatible.
- **Dashboard** – tokens per second while reading and writing, GPU and memory, swap, context fill
  per slot, draft acceptance, cache hits, and plain-language hints on what the numbers mean.
- **Runs as a service** – the server starts at login through launchd and stays up without the app.
  A keep-warm helper reloads the last model whenever none is in memory.
- **WireGuard** – forwards the API to the tunnel address for the devices you allow, and to nobody else.
- **Speed optimizer** – measures draft length, threads and batch size for a model and keeps the fastest.
- **Chat** – a small built-in chat for trying a model.

## Screenshots

| | |
|---|---|
| ![Dashboard](docs/screenshots/dashboard.png) **Dashboard** – speed, GPU, memory and cache at a glance | ![Models](docs/screenshots/models.png) **Models** – every GGUF with its settings; one click loads it |
| ![Operation](docs/screenshots/operation.png) **Operation** – the server and its helpers as login services | |

## Privacy

The engine keeps nothing. `llama-server` is started with `--log-disable` and its output goes to
`/dev/null`; the app has no request log either. Everything the dashboard shows comes from counters
the server holds in memory, and they start at zero when a model loads.

## Requirements

- Apple Silicon Mac, macOS 26 or newer
- `brew install llama.cpp`
- Swift 6.2 or newer to build (Xcode is not required)

## Install

Download `LlamaControl-<version>.zip` from the [latest release](https://github.com/nurkert/llaMACtrl/releases/latest),
unzip it and move *Llama Control* to Applications. The app is signed ad hoc and not notarized,
so macOS blocks the first start; allow it once:

```sh
xattr -dr com.apple.quarantine "/Applications/Llama Control.app"
```

`llamactl-<version>.zip` holds the command line companion, `SHA256SUMS.txt` the checksums of both.

## Build

```sh
swift test              # unit tests
Tools/build-app.sh      # builds "build/Llama Control.app"
swift build -c release --product llamactl   # the command line companion
```

Models, presets and keys live in `~/llm-local` (`router.ini`, `.router-key`, `models/`).
The folder is created on first launch and is readable only by you.

## Limits

- The interface is German only.
- `~/llm-local` is a fixed location.
- The helper services (keep-warm, client sync, tunnel watchdog) are not installed by the app yet.
- The app is signed ad hoc and not notarized; see *Install* for the first start.
- "Mac als Server" changes power settings and the GPU memory limit system-wide and asks for an
  administrator password to do so.

## Contributing

`Tools/check-secrets.sh` must pass before a push. The test workflow runs it on every push and pull
request, together with `swift test` and a build of the app and the command line tool.

A release is a tag: `git tag v1.2.0 && git push origin v1.2.0` runs the tests again, builds the app
with that version and publishes it with the command line tool and checksums.
`Tools/package-release.sh 1.2.0` builds the same archives locally into `build/release`.

## Licence

GPL-3.0, see [LICENSE](LICENSE).

The status orbs are [Thinking orbs](https://libraries.dev/orbs) by Jakub Antalik, MIT licensed;
their source and licence are in `Sources/Vendor/ThinkingOrbs`.
