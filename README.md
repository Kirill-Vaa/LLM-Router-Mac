# LLM Router for Mac

[![macOS](https://img.shields.io/badge/macOS-Apple%20Silicon-000000?logo=apple&logoColor=white)](#requirements)
[![Shell: zsh](https://img.shields.io/badge/shell-zsh-4EAA25?logo=gnubash&logoColor=white)](llm.zsh)
[![Powered by llama.cpp](https://img.shields.io/badge/powered%20by-llama.cpp-FF8C00)](https://github.com/ggml-org/llama.cpp)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Run local language models on your Mac with one command. LLM Router adds `llm` to your shell, which downloads models, switches between them and answers prompts right in the terminal. Behind it is the `llama-server` router from [llama.cpp](https://github.com/ggml-org/llama.cpp), which serves 15 preconfigured models through one OpenAI-compatible API.

## What you get

- Downloads: every model file is pinned to an exact revision and checked against its SHA-256 checksum. Interrupted downloads resume.
- Memory: `llm use` unloads the other models before it loads a new one, except the tiny `lfm`. A model that sits idle for 30 minutes goes to sleep and wakes on the next request.
- OpenCode: a ready-made [OpenCode](https://opencode.ai) config covers all 15 models.
- Presets: each model has its own sampling settings and context size, and most use speculative decoding to generate faster.
- Privacy: prompts are processed on your Mac. By default the router accepts only local connections and asks for an API key.
- Terminal use: `llm ask` streams answers and reads from pipes, and Tab completes commands and model names.

## Requirements

- Mac: Apple Silicon. The larger models are meant for 24 GB of memory or more, and the `small` set suits Macs with less.
- Software: zsh, which is the macOS default, and [Homebrew](https://brew.sh). The installer adds `llama.cpp`, `jq` and `fzf`.
- Disk: room for the models you choose.

## Quick start

1. Clone the repository and run the installer:

   ```bash
   git clone https://github.com/Kirill-Vaa/LLM-Router-Mac.git ~/LLM
   bash ~/LLM/install.sh
   exec zsh
   ```

   The installer generates an API key and adds one line to `~/.zshrc`. If you don't have an OpenCode config yet, it creates one.

2. Raise the GPU memory limit to 19 GB and keep it after a reboot:

   ```bash
   llm gpu --persist
   ```

   This value is meant for a 24 GB Mac. With less memory, skip this step and use the smaller models.

3. Download a model and load it. This also starts the router:

   ```bash
   llm pull qwen4
   llm use qwen4
   ```

4. Ask something:

   ```bash
   llm ask "Explain mixture of experts in two sentences"
   ```

To use a folder other than `~/LLM`, add `export LLM_SRC=/path/to/folder` to `~/.zshrc`, above the line the installer added.

## Models

Models ending in `-x` are uncensored.

| Model | Best for | Context |
| --- | --- | --- |
| `qwen4`, `qwen4-x` | Agents and reasoning. `qwen4` also reads images. | 64K |
| `inkling`, `inkling-x` | Agentic coding and tool use. | 64K |
| `tiel`, `tiel-x` | Coding. `tiel-x` is tuned for offensive security. | 128K |
| `qwen27`, `qwen27-x` | Chat with a dense 27B model. | 32K |
| `bonsai` | Agents and tool calling. | 32K |
| `minicpm` | Fast mid-size agent. | 64K |
| `mimo` | 9B agent. | 64K |
| `qwen9-x` | 9B chat. | 64K |
| `bolt` | Fast assistant and function calling. | 64K |
| `nanbeige` | 3B agent. | 32K |
| `lfm` | Routing, JSON and tool calls at 1.7B. | 32K |

`llm pull` also accepts sets:

| Set | Models |
| --- | --- |
| `core` | `qwen4`, `tiel`, `qwen27-x`, `inkling`, `lfm` |
| `small` | `mimo`, `qwen9-x`, `bolt`, `nanbeige`, `lfm` |
| `x` | `qwen4-x`, `tiel-x`, `qwen27-x`, `inkling-x`, `qwen9-x` |
| `all` | All 15 models |

## Commands

`llm help` shows every command and option.

| Command | What it does |
| --- | --- |
| `llm start`, `llm stop`, `llm restart` | Control the router. |
| `llm status` | Show loaded models, GPU memory and idle time. |
| `llm autostart on` | Start the router at login. |
| `llm logs [model]` | Follow the log of the router or of one model. |
| `llm ls` | List the models with their size, speed and state. |
| `llm use [model]` | Load a model, or pick one from a list. |
| `llm unload [model]` | Unload a model. |
| `llm pull <model or set>` | Download models and verify them. |
| `llm rm <model>` | Delete a model's files. Files shared with other downloaded models stay. |
| `llm ask "prompt"` | Ask a question. |
| `llm bench [model]` | Measure generation and prompt speed. |
| `llm chat` | Open the web UI and copy the API key. |
| `llm doctor` | Check the installation, the model files and the router. |

`llm ask` works in pipes. The answer goes to stdout and the model's reasoning to stderr, and `-q` hides the reasoning:

```bash
git diff | llm ask -m tiel "review this diff"
llm ask --no-think -q "one-line summary of RFC 9110" > summary.txt
```

## Connecting other apps

Any OpenAI-compatible client can use the router:

- Base URL: `http://127.0.0.1:8080/v1`
- API key: `llm key` copies it to the clipboard.
- Model: any name from `llm ls`.

```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H "Authorization: Bearer $LLM_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model": "qwen4", "messages": [{"role": "user", "content": "Hello!"}]}'
```

`llm env` exports `OPENAI_BASE_URL` and `OPENAI_API_KEY` in the current shell, for tools that read them.

If you already had an OpenCode config, the installer leaves it alone. Copy the `local` provider from [`opencode.jsonc`](opencode.jsonc) into it by hand.

## Configuration

Model presets live in [`models.ini`](models.ini). After editing it, run `llm reload`.

To change the settings below, export them in `~/.zshrc` above the line the installer added, open a new terminal and run `llm restart`. If autostart is on, run `llm autostart on` again to pass it the new values.

| Variable | Default | Purpose |
| --- | --- | --- |
| `LLM_DEFAULT` | `qwen4` | Model used until you load another one. |
| `LLM_HOST` | `127.0.0.1` | Address the router listens on. |
| `LLM_MARGIN_MB` | `2048` | Memory the router keeps free, in MiB. |
| `LLM_MODELS_MAX` | `2` | How many models can be loaded at once. |
| `LLM_PORT` | `8080` | Port of the router. If you change it, update `baseURL` in the OpenCode config too. |

## License

LLM Router for Mac is released under the MIT license (see [LICENSE](LICENSE)). llama.cpp and the models keep their own licenses.