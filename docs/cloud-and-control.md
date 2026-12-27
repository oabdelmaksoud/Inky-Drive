# Inky cloud and phone controls

## Choose how Automatic Mode handles requests

Stop the current session, tap the **wand** for Automatic Mode, then open **Settings → Complex requests**. Simple commands such as “Open Clock” run on the iPhone. For other requests, choose one option.

| Choice | What happens |
| --- | --- |
| **iPhone** | Apple Intelligence handles requests on the device. |
| **Muse** | Your paired Muse can receive speech picked up by the microphone and the entire screen, including notifications. Muse may save the conversation in its inbox. |
| **Cloud** | A provider you configure can receive transcribed requests, visible screen text including notifications, and completed steps. The provider and its model hosts can suggest phone actions. API charges may apply. |

Inky transcribes speech on the iPhone. The Cloud connection sends no microphone recordings or screenshots. **ChatGPT** remains a separate live session. Its sign-in is independent of the OpenAI API.

## Connect a cloud provider

Claude API access is separate from your [Claude subscription sign-in](https://support.claude.com/en/articles/9876003-why-is-claude-api-usage-billed-separately-from-my-paid-claude-plan).

1. Stop sharing, then tap **wand → Model**. Choose **Gemini**, **Claude**, **OpenAI API** or **OpenRouter**.
2. For Gemini, sign in to [Google AI Studio](https://aistudio.google.com/apikey) on your iPhone. For Claude, sign in to [Claude Console](https://platform.claude.com/settings/keys). Create or copy an API key and paste it into the matching provider’s key field in Inky.
3. Choose a chat model from the provider’s list or enter a **Custom model ID**. The model must follow JSON instructions. For OpenRouter, include the publisher and model separated by a slash.
4. For Gemini and Claude, optionally tap **Check API access**. This sends the key to the provider to list models without sending a prompt or screen text. A successful check does not guarantee that the selected model can answer requests.
5. Acknowledge screen-text sharing and tap **Save and use**. Inky keeps one key per provider in the device-only Keychain. Saving checks the input format locally.
6. Choose an approval mode and optional spoken replies. Start sharing only when the screen is safe to share. The first live request may incur API charges. One task can use several calls.
7. To stop using Cloud while keeping the saved key, switch to **iPhone** or **Muse**. To remove the key from Inky, stop sharing, select the provider in Settings and tap **Remove** for that key. To revoke the key everywhere, use your provider’s dashboard.

### OpenRouter free models

Go to **wand → Model → OpenRouter** and choose **Auto · Free models only** or **Choose a specific free model**. Opening the list loads OpenRouter’s public catalog without sending your key or screen text. Paste an [OpenRouter key](https://openrouter.ai/settings/keys) or keep your saved key, review the sharing notice, and tap **Save and use OpenRouter**.

[Auto](https://openrouter.ai/openrouter/free) can choose a different free model for each call. A specific free selection keeps its exact model ID. Capacity and model availability vary. If the free route fails, Inky won’t switch to a paid model.

Cloud replies share one local inbox across providers.

## Control and interruption

Stop sharing to change permissions. Build 144 shows **Allow sending, buying and deleting** on the main screen for the selected, configured provider. The shield opens Settings. The home control and the corresponding setting share one preference.

- **ChatGPT** checks recognized button labels locally when this switch is off. OpenAI can still require confirmation when it is on.
- **Muse and the wand** offer Guided, Balanced and Hands-free modes. Guided asks every time. Balanced allows navigation. Hands-free also allows routine edits. In Balanced or Hands-free, the switch allows clearly identified Send, Buy and Delete taps.
- **Auto-approve all** includes this permission and also covers other protected actions and unlabeled targets. Turn it off to change the narrower switch. Guided suspends the narrower choice until you select another mode.

Each cloud provider has its own choice. Replacing or removing a key resets that provider’s automatic approvals. Local processing and local processing with Muse assistance have distinct permissions. Label recognition can miss icons, unfamiliar wording or controls. Use Guided for unfamiliar tasks.

Open Inky to review an action, approve it once, then switch back to the original screen if prompted. Review can expire in less than 30 seconds. A changed target can invalidate approval. With notifications off, check the app manually.

In Automatic Mode, try “Stop, open Clock instead.” To hold a correction, say “Wait, open Clock” and then “Continue” within 20 seconds. Only a recognized single action can be held. Ambiguous corrections need a new command. During loudspeaker overlap only stopping is supported.

Tap **Stop** when you finish. ChatGPT can pause outbound video until controls recover.

If phone control drops during a Muse or Automatic Mode session, Inky pauses voice input and cancels the interrupted request and pending approvals. While screen sharing remains active, Inky can make up to two attempts in 20 seconds to reconnect to the same paired iPhone over the existing connection route. It resumes only after receiving a fresh screen image and confirming touch is ready. It never repeats the interrupted request. Check what happened on screen before asking again. If recovery fails, tap **Start sharing** to reconnect.

## Local verification

Run `swift test --jobs 2` and `bash Scripts/test-audio.sh`. Provider tests use simulated HTTP responses. For device checks, start with a harmless general question, then try opening Clock, declining a tap, changing the target before returning, and interrupting a spoken reply. Test audio route changes and loss of touch separately. Never share a live screen containing credentials during testing.
