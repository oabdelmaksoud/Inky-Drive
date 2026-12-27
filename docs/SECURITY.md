# Security and privacy in Inky

Inky can share the contents of your screen and control your iPhone. Start with a harmless task, stay present and tap **Stop** in Inky when you finish. Silence alone does not end a session.

## Before sharing

- Close sensitive apps and hide notification previews. Avoid passwords, payment screens and private messages. Replies can appear in the Dynamic Island.
- Pair only a device you control. Treat pairing codes, QR images, pairing records, sign-in links and API keys as credentials.
- Check which assistant is selected. Starting Inky’s local tunnel can interrupt an existing VPN. The tunnel does not keep cloud requests on the device.
- Treat text from webpages, messages and images as untrusted. It can mislead a model into taking actions you did not request.

## Where data goes

| Selected route | What to expect |
| --- | --- |
| On this iPhone only | Requests use local processing. Check that Muse assistance is disabled if you want this route alone. |
| Muse or iPhone with Muse | The paired Muse service can receive speech and screen content. The conversation may appear in the Muse inbox. |
| ChatGPT | A live session shares the microphone and screen with OpenAI. |
| Claude, Gemini, OpenAI API or OpenRouter | The selected provider and its model hosts can receive transcribed requests, visible text and completed steps. API charges may apply. |

Review the [provider setup guide](cloud-and-control.md) before connecting a key. Removing a saved key from Inky does not revoke it at the provider.

## Action permissions

**Allow sending, buying and deleting** applies to recognized button labels. Detection can miss icons, unfamiliar wording and keyboard actions. ChatGPT can still request confirmation through OpenAI.

For Muse, local and cloud control, **Guided** asks before each action. **Auto-approve all actions** is broader and can also permit unlabeled taps. Check the selected provider’s permissions before every session. Use Guided and leave automatic approval off when testing unfamiliar workflows.

## Report a vulnerability

Contact a repository maintainer privately through an established channel. Avoid posting exploit details in GitHub issues, even in a private repository. Include the affected build, the authorization boundary involved and a minimal reproduction with synthetic data. Omit account identifiers, screenshots of personal apps, raw diagnostics and credentials.

If a credential was exposed, stop sharing and revoke it with the relevant service. Removing a file from the latest commit does not erase earlier copies.
