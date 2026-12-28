<div align="center">

<img src="docs/assets/app-icon.png" alt="Prompt Optimizer & Model Recommender Bar Icon" width="92" />

# Prompt Optimizer & Model Recommender Bar

**A native macOS floating toolbar for Claude Desktop, Antigravity IDE, Antigravity, zCode (GLM), and OpenAI Codex — with automatic Light/Dark host-adaptive themes, 1-click complexity-aware Model Recommendation, and 1-click Prompt Optimization.**

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](https://github.com/timurabi3/prompt-optimizer-model-bar)
[![Swift](https://img.shields.io/badge/Swift-AppKit%20Native-F05138?logo=swift&logoColor=white)](Package.swift)
[![Hosts](https://img.shields.io/badge/Hosts-Claude%20%7C%20Antigravity%20%7C%20zCode%20%7C%20Codex-2563EB)](#supported-desktop-apps--models)
[![CI Check](https://github.com/timurabi3/prompt-optimizer-model-bar/actions/workflows/check.yml/badge.svg)](https://github.com/timurabi3/prompt-optimizer-model-bar/actions/workflows/check.yml)
[![License](https://img.shields.io/badge/License-Apache%202.0%20%2B%20Commons%20Clause-4B5563)](LICENSE)

<br /><br />

<a href="https://github.com/timurabi3/prompt-optimizer-model-bar/releases/latest/download/PromptOptimizerModelBar-macOS-universal.dmg">
  <img src="https://img.shields.io/badge/Download%20for%20macOS-Universal%20.dmg-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS (.dmg)" height="42" />
</a>
&nbsp;&nbsp;
<a href="https://github.com/timurabi3/prompt-optimizer-model-bar/releases/latest">
  <img src="https://img.shields.io/github/v/release/timurabi3/prompt-optimizer-model-bar?style=for-the-badge&label=Latest%20Release&color=1F2937" alt="Latest Release" height="42" />
</a>

<sub><b>macOS 13+ Universal (Apple Silicon &amp; Intel)</b> · Drag-and-Drop <code>.dmg</code> Installer · Ready to launch cleanly into Applications</sub>

</div>

<p align="center">
  <img src="docs/assets/hero-showcase.png" alt="Floating model bar synced to Light Claude Desktop, Dark Antigravity IDE, and OpenAI Codex" width="100%" />
</p>

---

> **Shoutout to Ethan Sarif-Kattan** for creating the original [Codex Model Bar](https://github.com/EthanSK/codex-model-bar). His macOS toolbar is the foundation of this fork.

## Install in 10 Seconds (macOS `.dmg`)

<p align="center">
  <img src="docs/assets/dmg-installer.png" alt="Prompt Optimizer Model Bar macOS drag-and-drop DMG installer window" width="76%" />
</p>

1. Click **[Download for macOS (.dmg)](https://github.com/timurabi3/prompt-optimizer-model-bar/releases/latest/download/PromptOptimizerModelBar-macOS-universal.dmg)** above (or grab `.zip` + `SHA256SUMS.txt` on the [Releases page](https://github.com/timurabi3/prompt-optimizer-model-bar/releases/latest)).
2. Open the downloaded `.dmg` and **drag `Codex Model Bar.app` into `Applications`**.
3. Launch from **Applications** and allow **Accessibility** access when macOS prompts (**System Settings → Privacy & Security → Accessibility**).

> **First-launch Gatekeeper note:** Community release binaries are ad-hoc signed without an Apple Developer ID. On first open, hold **Control + Click → Open** (or run `xattr -cr "/Applications/Codex Model Bar.app"`) once.

---

Drag any empty area of the toolbar to move it. The toolbar follows its host window and snaps to clear space when available. When the window leaves no space beside it, as in full screen, a toolbar dropped on the window stays there, clear of the close, minimise and zoom buttons. Drag any edge or corner to resize it. Double-click an empty area to restore automatic placement and sizing.

**Recommend Model** reads the active chat when the host exposes it through macOS Accessibility and conversation context is enabled. It uses the accessible transcript to interpret short follow-ups. The result shows whether chat context was included.

## Why Use It

| Feature | What It Does |
| :--- | :--- |
| **Per-App Model Isolation** | Shows **only** Anthropic models on Claude Code, native Gemini/Claude/Orchestrator models on Antigravity IDE, and GPT models on Codex — never leaking one app's buttons onto another. |
| **Automatic Light / Dark Theme** | Matches bright Claude Desktop (`#FFFFFF`, warm copper accent) and dark Antigravity IDE (`#1F1F1F`, sapphire accent) with **zero Screen Recording permission**. Right-click → **Appearance** to override anytime. |
| **Recommend Model** | Evaluates your unsent draft's engineering complexity against live model capabilities, effort levels, and quota cost via a warm `agy acp` worker — and applies the winning pick back to your composer in one click. |
| **Optimize Prompt** | Reads your draft, attached composer/chat images (multimodal vision), file chips, workspace/tab title, target model, and conversation history to rewrite shorthand prompts into specification-grade instructions — then swaps into the composer with **Apply** (plus 1-click **Restore Original**). |
| **Per-App Prompt Bar Switches** | **Settings → Prompt Bar** turns the bar on or off for each app on its own: Codex, Claude, Antigravity IDE, Antigravity and zCode (GLM). A switched-off app is not watched at all. Open Codex Model Bar again (Finder, Spotlight) to get back to Settings if every bar is off. |
| **Time-Left Counter** | While **Recommend Model** or **Optimize Prompt** runs, the progress bar's caption shows the percentage and an estimated time left (`64% · ~5s left`), built from how long earlier runs with the same model took on this Mac. |
| **Native AppKit Speed & Privacy** | Pure macOS Swift floating bar following each desktop window at 30 Hz. Prompts and secrets never touch diagnostic logs; API keys stay strictly inside **macOS Keychain**. |

---

## Codex Workflow Demos

### Optimize a rough prompt and apply it in Codex

Start with a rough draft, click **Optimize Prompt**, review the rewrite, then click **Apply to Codex**. The rewritten prompt lands back in the composer, ready to review and send.

If you edit the composer before applying, review the new draft before choosing **Overwrite**. Another edit prompts you again. **Restore Original** brings back the text you replaced, including any edits you confirmed. If you type after applying, Restore leaves your newer draft in place.

<p align="center">
  <img src="docs/assets/demo-codex-prompt-optimization.gif" alt="A rough webhook retry request is rewritten into a structured prompt and applied to the unsent Codex draft" width="100%" />
</p>

[Watch the optimization demo in MP4](docs/assets/demo-codex-prompt-optimization.mp4)

### Get a model recommendation for your draft

Click **Recommend Model** to see a model, reasoning level, and explanation for the draft. **Apply Recommendation** updates the Codex selection while the draft stays in the composer.

<p align="center">
  <img src="docs/assets/demo-codex-model-recommendation.gif" alt="Codex Model Bar evaluates an unsent draft, recommends GPT-6.2-Astra with High reasoning, and applies the selection" width="100%" />
</p>

[Watch the recommendation demo in MP4](docs/assets/demo-codex-model-recommendation.mp4)

*Illustrated workflows use native Model Bar panels, example results, and a staged Codex composer.*

---

## Live Demos

### Automatic Host & Adaptive Theme Switching

Switches smoothly between bright **Claude Desktop (`Claude Code`)**, dark **Antigravity IDE (`#1F1F1F`)**, and **OpenAI Codex** while updating available models, accents, and reasoning depth controls in real time.

<p align="center">
  <img src="docs/assets/demo-adaptive-theme.gif" alt="Live adaptive Light and Dark theme switching across Claude Desktop, Antigravity IDE, and Codex" width="90%" />
</p>

### 1-Click Prompt Optimization & Model Recommendation

Shows real **Optimize Prompt** (`Apply to Antigravity`) and **Recommend Model** (`Apply Recommendation` in Claude Code) round-trips from unsent draft to applied selection.

<p align="center">
  <img src="docs/assets/demo-advisor-workflow.gif" alt="1-click Optimize Prompt and Recommend Model workflows" width="90%" />
</p>

### Real macOS Liquid-Glass Floating Bars

Auto-wraps cleanly into a compact frosted pill beside narrow sidebars (`Antigravity IDE` & `OpenAI Codex`), or expands into a slim single row when space opens up.

<p align="center">
  <img src="docs/assets/demo-live-bars.gif" alt="Real macOS frosted liquid-glass floating bars across Antigravity IDE, Codex, and Claude" width="90%" />
</p>

> **HD Walkthrough Video:** Download or play [docs/assets/demo-walkthrough.mp4](docs/assets/demo-walkthrough.mp4) (`1280×720`, H.264).

---

## Screenshots

<p align="center">
  <strong>Real macOS Liquid-Glass Captures (Compact &amp; Full-Width)</strong><br /><br />
  <img src="docs/assets/live-macos-bars.png" alt="Live macOS liquid-glass floating toolbars captured on Antigravity IDE, OpenAI Codex, and Claude Code" width="96%" />
</p>

<table>
  <tr>
    <td width="50%" align="center">
      <strong>Claude Desktop — Light Adaptive & Model Advisor</strong><br /><br />
      <img src="docs/assets/claude-light-recommend.png" alt="Light frosted Claude Code toolbar and Model Recommendation popover" width="100%" />
    </td>
    <td width="50%" align="center">
      <strong>Antigravity IDE — Dark Adaptive & Prompt Optimizer</strong><br /><br />
      <img src="docs/assets/antigravity-dark-optimize.png" alt="Dark Antigravity IDE toolbar and Optimized Prompt popover" width="100%" />
    </td>
  </tr>
</table>

<p align="center">
  <strong>Independent Settings for Model Evaluation vs. Prompt Optimization</strong><br /><br />
  <img src="docs/assets/advisor-settings.png" alt="Native macOS Advisor & Optimizer Settings window" width="76%" />
</p>

---

## Supported Desktop Apps & Models

| Host App | Default Visible Strip | Effort & Speed Switching | Adaptive Theme Source |
| :--- | :--- | :--- | :--- |
| **Claude Desktop (`Code` tab)** | `Haiku 5.5` · `Sonnet 5.5` · `Opus 5.5` · `Fable 5.2` | Effort (`Low`..`Ultracode`) via native `Model:` popup | `~/Library/Application Support/Claude/config.json` + macOS appearance |
| **Antigravity IDE** | `Hydrogen` · `Carbon` · `Neon` · `Orchestrator` · `Orchestrator Carbon` · `Sonnet 5.5` · `Opus 5.5` *(plus `Orchestrator Argon`, `GPT-OSS 120B` toggleable via menu)* | Popup menu + hover effort submenu (`Low`, `Medium`, `High`, `Extra High`, `Auto`) | `Antigravity IDE/User/globalStorage/state.vscdb` (`colorThemeData`) + `settings.json` |
| **Antigravity** (`com.google.antigravity`, tracked apart from the IDE) | Same Antigravity catalog as the IDE | Same popup menu + effort submenu as the IDE | `Antigravity/User/globalStorage/state.vscdb` (then the IDE's) + macOS appearance |
| **zCode (GLM)** (`dev.zcode.app`) | `GLM-5.4` · `GLM-5.3` · `GLM-5.3-Flash` *(plus `GLM-5.2` toggleable via menu)* | `Select model` popover + `Effort` slider (`Low`, `High`, `Max` for GLM-5.3 / Flash) | macOS appearance |
| **OpenAI Codex Desktop** | Live workspace GPT models (`GPT-6-Luna`, `GPT-6.1 Terra`, `GPT-6.2-Sol`, `GPT-6.2-Astra`, …) | Reasoning slider (`keybindings.json`) + `Standard / Fast / Ultrafast` cycle | `~/.codex/config.toml` + macOS appearance |

---

## Multi-Provider Support (Recommend Model vs. Optimize Prompt)

Configure **Model Evaluation** (`Recommend Model`) and **Prompt Optimization** (`Optimize Prompt`) independently in **Advisor & Provider Settings…** — for example, run fast cheap triage with **Gemini 4 Hydrogen** or local **Ollama**, while rewriting complex prompts on **Anthropic Claude**, **OpenAI**, **DeepSeek**, or **Gemini 4 Neon**.

| Provider | Default Evaluation / Optimization Picks | Live Model Discovery | Credential Storage |
| :--- | :--- | :--- | :--- |
| **Google Gemini** | `gemini-4-hydrogen` (Medium, 45s) / `gemini-4-neon` (XHigh) *(warm CLI `agy acp`, Local Proxy, or API)* | Proxies + `agy models` | Optional Keychain (`gemini_api_key`) |
| **OpenAI** | `gpt-4.1-mini` / `gpt-4.1` *(also supports `o3`, `o4-mini`, `gpt-5` reasoning effort)* | `GET /v1/models` | macOS Keychain (`openai_api_key`) |
| **Anthropic Claude** | `claude-haiku-4-5` / `claude-sonnet-4-6` *(`claude-opus-4-6`, Messages API)* | `GET /v1/models` | macOS Keychain (`anthropic_api_key`) |
| **OpenRouter** | `google/gemini-2.5-flash` / `anthropic/claude-sonnet-4.5` | `GET /v1/models` | macOS Keychain (`openrouter_api_key`) |
| **DeepSeek** | `deepseek-chat` / `deepseek-reasoner` | `GET /v1/models` | macOS Keychain (`deepseek_api_key`) |
| **Ollama (Local)** | `qwen2.5-coder:7b` / `qwen2.5-coder:14b` *(local privacy)* | `GET /api/tags` | None required |
| **Custom OpenAI-Compatible** | Any OpenAI `/v1/chat/completions` base URL & model ID | `GET /v1/models` | Optional Keychain bearer token |

---

## Install (one-liner)

```bash
# Homebrew
brew install --cask timurabi3/tap/model-bar

# Or curl (no Homebrew required)
curl -fsSL https://raw.githubusercontent.com/timurabi3/prompt-optimizer-model-bar/main/install.sh | bash
```

Or download [`PromptOptimizerModelBar-macOS-universal.dmg`](https://github.com/timurabi3/prompt-optimizer-model-bar/releases/latest/download/PromptOptimizerModelBar-macOS-universal.dmg) directly from [Releases](https://github.com/timurabi3/prompt-optimizer-model-bar/releases/latest).

## Quick Start (Build from Source)

Requirements: **macOS 13 or later**, **Xcode Command Line Tools** (`xcode-select --install`), and at least one supported host app (**Claude Desktop**, **Antigravity IDE**, **Antigravity**, **zCode**, or **OpenAI Codex**).

```sh
git clone https://github.com/timurabi3/prompt-optimizer-model-bar.git
cd prompt-optimizer-model-bar

# Run offline unit + UI integration tests
swift test --scratch-path .build.noindex

# Build, sign, install to ~/Applications, and launch
./scripts/build-app.sh

# Build a universal macOS drag-and-drop .dmg + .zip + SHA256SUMS.txt
./scripts/build-dmg.sh
```

### Granting Accessibility Access

1. On first launch, macOS asks for **Accessibility** (**Privacy & Security → Accessibility** / **Device Control and Data Access**).
2. Enable **Codex Model Bar** and click **Restart App** inside the bar's built-in guide if you already had another build enabled.
3. For local rebuilds without re-granting permission on every build, `./scripts/build-app.sh` automatically signs with your **Developer ID Application**, **Apple Development**, or local code-signing identity (`CODEX_MODEL_BAR_SIGN_ID`) before falling back to ad-hoc (`-`). Public distributions should use a **Developer ID Application** certificate plus `xcrun notarytool` notarization.

---

## Architecture & Controls

```text
Sources/
├── CodexModelBarCore/       Pure Swift logic: host theme resolution, prompt builder, strict JSON parsers,
│                            Antigravity/Claude/Codex model catalogs, placement math, diagnostic ring logger
├── CodexNativeControls/     Shared macOS Accessibility & balanced CGEvent keystroke/focus primitives
└── CodexModelBar/           AppKit floating toolbar, 30 Hz window tracker, host-adaptive chrome,
                             Advisor popovers, Settings window, Keychain storage, Gemini/proxy/CLI client
Tests/
├── CodexModelBarCoreTests/  Unit tests for parsing, themes, placement, prompt building, model catalogs
└── CodexModelBarUITests/    AppKit integration tests, mocked advisor pipelines, showcase renderer, gated E2E
```

### Right-Click Toolbar Menu

- **Models** — toggle optional/legacy model buttons per app (`Hydrogen`, `GPT-OSS 120B`, etc.)
- **Appearance** — `Auto (Match App)`, `Light`, or `Dark`
- **Advisor & Provider Settings…** — pick separate providers (**Gemini**, **OpenAI**, **Anthropic**, **OpenRouter**, **DeepSeek**, **Ollama**, or **Custom OpenAI-Compatible**), models, reasoning levels, and API keys for **Model Evaluation** vs. **Prompt Optimization**
- **Open at Login** / **Refresh** / **Quit**

### Privacy & Diagnostics

- **Zero prompt or secret logging:** Diagnostics live locally at `~/Library/Logs/Codex Model Bar/diagnostic.log` (rotating `2 MiB` cap) and record only counts, latencies, host theme polarity, and failure reasons — never prompt text, conversation snippets, or keys.
- **UserDefaults + Application Support only for non-secrets:** Hidden model toggles live in macOS preferences; editable model benchmarks & pricing live in `~/Library/Application Support/Codex Model Bar/model-database.json` (`schemaVersion: 3`).
- **Credentials in Keychain:** Optional API keys stay strictly inside macOS **Keychain** (`SecItemAdd` / `SecItemCopyMatching`).

---

## License & Attribution

Licensed under **Apache License 2.0 with Commons Clause v1.0** — see [LICENSE](LICENSE) and [LICENSING.md](LICENSING.md).

Originally forked from [EthanSK/codex-model-bar](https://github.com/EthanSK/codex-model-bar) by **Ethan Sarif-Kattan**, and extended by **Timur Oral** (`timurabi3`) with Claude Desktop Anthropic isolation, Accessibility trust loop hardening, Antigravity IDE support, zero-permission host-adaptive theming, and the AI Model Advisor & Prompt Optimizer suite.

*Codex, ChatGPT, Claude, Antigravity, and Gemini are trademarks of their respective owners. This project is an independent developer tool.*
