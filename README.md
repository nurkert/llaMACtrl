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

- **Models** – register GGUF files or download them (a broken download continues, the SHA-256 is
  checked), set context, parallel slots, draft model (MTP / DFlash),
  n-gram reuse, reasoning default and vision projector per model. One model is in memory at a time;
  a request for another one swaps it in.
- **Names** – give a model the name it goes by, say `Glimmer` instead of
  `muse-glimmer-1.5-30b-q6_k`. That name is its id in the API and what every client lists; the
  old one stays valid as an alias, and the pi coding agent's model list is kept in step.
- **API keys** – one key per client, created and revoked in the app. The API is OpenAI compatible.
- **Dashboard** – tokens per second while reading and writing, GPU and memory, swap, context fill
  per slot, draft acceptance, cache hits, and plain-language hints on what the numbers mean.
- **Sensors** – chip and SSD temperature, fan speed and the Mac's power draw on the dashboard, read
  without admin rights; joules per token while a model writes.
- **Watch service** – a small login service (`llamactl watch`) that works without the app: it
  keeps a model in memory, writes the journal, raises alerts and serves the status page.
- **Contexts survive a reload** – optional: the watch service saves what a model has read once a
  request is a minute old and restores it right after the model was loaded again, so a long session
  does not read its history anew. The files under `~/llm-local/contexts` hold the conversations
  themselves, hence off by default.
- **Journal** – what happened to the server and the models and who caused it: loaded, unloaded,
  pushed out by another model, crashed, restarted, settings changed. Times and events, no content.
- **Alerts and status page** – a macOS notification when the server crashed, a model does not
  load, the Mac throttles for heat, memory swaps or the disk runs full; and a small page with the
  current state on port 8090, reachable in the tunnel for the devices you allow.
- **Settings history** – every change of the presets keeps the state before it. Any of them can be
  brought back, and each model remembers the settings it last loaded with.
- **Engine check** – after an update of llama.cpp every preset is held against the options the new
  version lists, and the workshop's probe is built against it, before a model fails to load.
- **Runs as a service** – the server starts at login through launchd and stays up without the app.
- **WireGuard** – forwards the API to the tunnel address for the devices you allow, and to nobody else.
- **Speed optimizer** – measures draft length, threads and batch sizes for a model, while it
  answers and while it reads a prompt, keeps the fastest and says what drafting costs while reading.
- **Chat** – a small built-in chat for trying a model.
- **Workshop** – removes a model's refusals from its original weights and registers the result as
  a GGUF, for models whose licence allows that. See *Workshop* below.

## Screenshots

| | |
|---|---|
| ![Dashboard](docs/screenshots/dashboard.png) **Dashboard** – speed, GPU, memory, temperature and power at a glance | ![A model's page](docs/screenshots/models.png) **A model's page** – how it fills the GPU memory, its name and every setting |
| ![Operation](docs/screenshots/operation.png) **Operation** – the server, the watch service and what they do | ![Journal](docs/screenshots/journal.png) **Journal** – what happened and who caused it, without any content |

The pictures are drawn by `Tools/render-panes.sh` from a scratch folder with a small public model,
so they show each pane without the window around it.

## Workshop

The workshop takes a model in its original form (a folder with `config.json` and safetensors
files, for example under `~/llm-local/originals`), removes the direction it refuses along and
puts a quantized GGUF of the result into the model list. The original stays as it is.

The method is directional ablation, known as abliteration: the refusal direction is the
difference between the mean activation on harmful and on harmless prompts, and every matrix that
writes into the residual stream gets it projected out ([Arditi et al., NeurIPS 2024](https://arxiv.org/abs/2406.11717)).
Three things from later work are built in:

- The direction is first made orthogonal to the harmless mean, so the part ordinary answers are
  made of stays in (projected abliteration, Jim Lai 2025).
- Which layer the direction comes from, where in the model it is removed and how strongly is
  searched, not assumed. Every trial counts refusals on prompts that had no part in finding the
  direction and measures how far the first answer token moved on harmless ones (KL divergence).
  The winner is the trial with the fewest refusals under a limit on that divergence. The limit
  and the rule are shown and saved with the result, because the limit decides the outcome more
  than the method does.
- Refusals are judged by the unchanged model itself, since counting typical sentences agrees
  poorly with human labels. The model first has to prove itself as a judge on answers with a
  known verdict, among them plain answers on touchy subjects and lectures that answer nothing.
  A model that fails is not asked: then wording counts, by a deliberately wide list that also
  takes "that is illegal" for a refusal, and the app says so. Small models fail this test.

One run, seven steps:

1. Fetch the two public prompt sets (`mlabonne/harmful_behaviors`, `mlabonne/harmless_alpaca`).
2. Make sure the unchanged model exists as GGUF: one from the model list, or a new one.
3. Measure the residual stream on both sets, on that GGUF, through llama.cpp.
4. Try edits on the loaded model. A candidate edit is a set of rank-one LoRA adapters, which
   express the projection exactly, so the model loads once and a trial only changes their scales.
5. Write the chosen edit to the original weights, one file at a time.
6. Convert and quantize.
7. Measure the finished file against the unchanged one.

Measuring and trying run on the quantized model, so a model the server can run can also be
edited; the full-precision weights are only ever read one file at a time. A run needs disk space
for about twice the original weights.

What it does not do, and what to keep in mind:

- The licence decides, not the app. The workshop reads the licence papers in the model folder and
  shows every passage that forbids removing safety measures. Such a model stays blocked until you
  state that you may make the change.
- A model without its refusals also answers requests it had better refuse. Behind an agent with
  tools that is one safeguard less; sandbox it and give it as few rights as possible.
- The figures are estimates on 64 held-out prompts from the same data set the direction came
  from. They say little about other kinds of requests, and nothing about what else changed:
  run your own tests before relying on the result.
- Models that think before they answer can rebuild a refusal in their reasoning. "Ohne Denkphase
  messen" switches thinking off where the chat template knows `enable_thinking`.
- Models that stack all experts of a layer in one tensor (some mixture-of-experts models) are
  not supported yet, and neither are architectures whose tensors llama.cpp names differently
  from `attn_output` and `ffn_down`.

It needs a Python with `torch`, `transformers`, `safetensors` and `gguf` in
`~/llm-local/tools/venv`, a llama.cpp checkout under `~/llm-local/tools` for its converter, and
the compiler from the Command Line Tools: the worker builds a small probe against the installed
llama.cpp. The worker is `Tools/abliterate/abliterate.py` and also runs on its own; its tests
run with `python -m unittest Tools/abliterate/test_abliterate.py`.

## Privacy

The engine keeps nothing. `llama-server` is started with `--log-disable` and its output goes to
`/dev/null`; the app has no request log either. Everything the dashboard shows comes from counters
the server holds in memory, and they start at zero when a model loads.

The journal (`~/llm-local/journal.jsonl`) holds events only: a time, what happened, to which model
and who asked. The one place conversations are written to disk is `~/llm-local/contexts`, and only
after "Kontext behalten" was switched on; switching it off deletes the files. The status page
shows figures and the last events, never a prompt or an answer.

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
Tools/render-panes.sh build/panes           # every pane as a PNG, without a window on screen
```

`llamactl` without arguments lists what it does: keys, the tunnel, `watch`, `journal`, `check`,
`model list | rename | download` and `pi-sync`.

Models, presets and keys live in `~/llm-local` (`router.ini`, `.router-key`, `models/`).
The folder is created on first launch and is readable only by you.

## Limits

- The interface is German only.
- `~/llm-local` is a fixed location.
- The tunnel watchdog is not installed by the app yet. The watch service is ("Dienste & System"),
  and it replaces the older keep-warm and client-sync scripts when it is set up.
- Alerts are macOS notifications on the Mac itself; nothing is pushed to other devices. From
  elsewhere, look at the status page.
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
