# ChatGPT and Muse in Inky

Stop sharing before switching assistants. Select **ChatGPT** to use the saved ChatGPT sign-in, or select **Muse** to use your paired Muse in Call or Quiet mode. Both require a network connection. Check the [privacy guide](SECURITY.md) before sharing your screen.

When upgrading from a retired assistant, Inky selects ChatGPT and shows the sharing guide before the first new session. Existing ChatGPT and Muse selections stay in place.

## Listening timeout

Open **Settings → Listening timeout** in either assistant before starting a session. The setting applies to both ChatGPT and Muse. The default, **Never**, keeps screen and microphone sharing active through silence. Tap **Stop** when you finish. A lost connection or an interruption can still end a session.

Choose **1, 2, 5, 10, 15, 30 or 60 minutes** to stop sharing automatically after inactivity. Actions, replies and resuming a session restart the timer. Muse Quiet also resets it when it submits a request. If you’re speaking when the timer expires, Inky allows up to 30 extra seconds.

## Send a message by voice

Turn on **Allow sending, buying and deleting** for the selected assistant before sharing. This switch also affects other protected buttons. Name the app, recipient and message in your request. To prepare text without sending it, say “Draft” instead. Verify delivery in the conversation before repeating a request.

ChatGPT can still request confirmation. Muse checks its session permission and can use a Send icon when iOS supplies its label and the exact new draft is visible beside it. Guided still asks for approval, and Balanced may ask before typing. If the recipient or draft is uncertain, check the conversation yourself.

## Extreme

Extreme starts off for each assistant. Enable Allow first, then Extreme. Turning Allow off clears Extreme. Stop sharing before changing either switch. Use Extreme only when you are comfortable with the assistant completing the requested action without a separate prompt. A purchase can cost money and a deletion may be permanent.

- ChatGPT can act on explicit spoken requests to purchase, delete, submit forms or change app settings. It can also use Return, Tab, Escape, arrow keys, backward deletion, Select All and Undo. Long text still travels in portions of up to 4,096 UTF-8 bytes. OpenAI can decline actions or require confirmation.
- Muse can type in Balanced mode, edit a verified focused field, submit a form and use additional recognized buttons, including checkout, deletion and permission choices. Plans can contain up to 32 steps instead of 16. Guided disables Extreme. Auto-approve all includes Allow and can authorize unlabeled taps independently of Extreme.

Keep authentication and credentials under your control. Check the final screen before repeating a command. Both assistants depend on a network connection and active screen sharing.

## Listening during playback

While iOS reports audio from another app, ChatGPT and Muse keep listening and show replies as text. Inky cuts off spoken replies and silences reply alerts. When playback stops, the next reply follows your saved voice settings. An interrupted reply stays silent. Some players keep their audio session active briefly after you pause.

For clear phone commands, Muse is asked to act first and skip spoken acknowledgments. It can still ask for clarification or required confirmation. The live service controls when it sends audio and commands.

Both assistants mix with other apps and request speech-sensitive playback reduction. ChatGPT uses voice processing to reduce speaker echo and falls back to regular capture if the voice audio unit fails to start. Muse uses its voice-processing input. Other apps or iOS interruptions can still pause capture. Check the listening indicator if a command is missed.

## Control and interruption

Stop sharing to change permissions. Check **Allow sending, buying and deleting** separately for each assistant.

- **ChatGPT** checks recognized button labels locally when this switch is off. OpenAI can still require confirmation when it is on.
- **Muse** offers Guided, Balanced and Hands-free modes. Guided asks every time. Balanced allows navigation. Hands-free also allows routine edits. In Balanced or Hands-free, the switch allows clearly identified Send, Buy and Delete taps.
- **Auto-approve all** includes this permission and also covers other protected actions and unlabeled targets. Turn it off to change the narrower switch. Guided suspends the narrower choice until you select another mode.

Label recognition can miss icons, unfamiliar wording or controls. Use Guided for unfamiliar tasks.

Open Inky to review an action, approve it once, then switch back to the original screen if prompted. Review can expire in less than 30 seconds. A changed target can invalidate approval. With notifications off, check the app manually.

Tap **Stop** when you finish. ChatGPT can pause outbound video until controls recover.

If phone control drops during a Muse session, Inky pauses voice input and cancels the interrupted request and pending approvals. While screen sharing remains active, Inky can make up to two attempts in 20 seconds to reconnect to the same paired iPhone over the existing connection route. It resumes only after receiving a fresh screen image and confirming touch is ready. It never repeats the interrupted request. Check what happened on screen before asking again. If recovery fails, tap **Start sharing** to reconnect.

## Local verification

Run `swift test --jobs 2` and `bash Scripts/test-audio.sh`. Provider tests use simulated HTTP responses. For device checks, start with a harmless general question, then try opening Clock, declining a tap, changing the target before returning, and interrupting a spoken reply. Test audio route changes and loss of touch separately. Never share a live screen containing credentials during testing.
