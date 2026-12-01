# Sightread

A native menu bar teleprompter for macOS 13 Ventura or later on Apple silicon and Intel.

## Open the app

1. Unzip the download and open **Sightread.app**. The app sits in the menu bar and starts with its overlay centered near the top of your built-in display.
2. Drag the small grip in the top row to align the overlay with your camera. Drag a window edge to resize. Open the sliders button to adjust the text size and scroll speed.
3. Open **Script** and paste your notes, or open **AI** to ask a question.

The packaged app is ad hoc signed. If Gatekeeper blocks the download, use the local build instructions below.

If the overlay is hidden, double-click **Sightread.app** again or choose **Position Under Camera** from its menu bar icon.

When updating, choose **Quit Sightread** from the menu bar icon before opening the new app. The first line of that menu shows the running version.

## Choose an AI provider

Open the sliders menu and choose **AI Settings**.

- **Gemini** is the default. Paste a key from a free-tier Google AI Studio project with billing disabled and keep the default model, `gemini-3.1-flash-lite`. Google lists free text and image input for this model on eligible projects, subject to quota. Google may use content sent on the free tier to improve its products. [Get a Gemini key](https://aistudio.google.com/apikey) · [Gemini pricing](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.1-flash-lite)
- **Local Ollama** runs text and screenshots on your Mac with no API key or per-request charge. Install and open Ollama, then run `ollama pull gemma3:4b` in Terminal once. Select **Local Ollama** and save. The model is a multi-gigabyte download and inference speed depends on your Mac. [Get Ollama](https://ollama.com/download/mac)
- **OpenAI** uses your existing key and model settings. API billing is separate from ChatGPT. [OpenAI API billing](https://platform.openai.com/settings/organization/billing/overview)

## Ask a question

- In **AI Settings**, save a **Conversation prompt** to set the instructions for every question and follow-up. For example, enter “Give me the answer first, then two short bullets.” Changing the prompt starts a fresh chat. You can leave it blank to use the app's default instructions.
- Type a question in **AI** and press Return or **Send**. With Gemini, the reply appears in the reader as it arrives. The question field stays visible and editable while the reply comes in. You can type the next draft without using the pencil again.
- Click **Mic** beside the question field and speak. On first use, allow Microphone and Speech Recognition access. Your words appear in the question field as you speak. Click **Stop mic** to review the draft, or click **Send** when the words you want are visible. Supported languages use on-device recognition. Microphone audio stays on your Mac. Send submits the transcribed text as part of your question.
- To ask about a screenshot, paste a copied image using the clipboard button or choose an image file using the paperclip. To copy a new region screenshot, press **Control–Shift–Command–4** and select the region. A screenshot can be sent by itself or with a question.
- **Stop** cancels the app’s request and keeps the draft. **New chat** in the sliders menu clears the visible answer and conversation context. Recent turns and the most recent screenshot can be sent again as context for follow-ups. Chat and scripts are held in memory until you quit.
- API keys are kept separately in macOS Keychain. Pressing Send submits the question, attachments, and recent context to the selected provider. Changing providers clears recent context. OpenAI requests use response storage disabled.
- If Gemini reports a quota problem, check the project’s rate limits or choose Local Ollama. If OpenAI reports a temporary limit, retry after the indicated delay. For a token limit, a shorter prompt or a fresh chat can also help. [Gemini rate limits](https://ai.google.dev/gemini-api/docs/rate-limits) · [OpenAI usage limits](https://platform.openai.com/settings/organization/limits)

## Read without moving the pointer

| Shortcut | Action |
|---|---|
| Option–Shift–Command–↓ | Scroll down |
| Option–Shift–Command–↑ | Scroll up |
| Option–Shift–Command–P | Play or pause auto-scroll |
| Option–Shift–Command–H | Hide or show the overlay |

The shortcuts work from other apps when macOS can register them. Drag the slider to adjust auto-scroll speed. The shortcuts move only the teleprompter’s text and leave the system pointer where it is.

## Screen sharing

Share a **specific app window or browser tab** and leave the teleprompter in its own window. Confirm what appears in your meeting app’s preview or from a second device. For full-display sharing, hide the teleprompter before sharing if the overlay needs to stay private.

The overlay requests exclusion through macOS’s legacy window-sharing setting. Newer capture systems can still include it in full-display shares. Screen sharing platforms and system inspection tools can vary.

## Build from source on your Mac

Install Apple’s Command Line Tools with `xcode-select --install` if needed. Then open Terminal, change into the cloned repository or the bundled `Source` folder, and run:

```bash
bash build.sh
open "build/Sightread.app"
```

The included source has no third-party runtime dependencies. The build script creates an ad hoc signed universal Mac app locally.
