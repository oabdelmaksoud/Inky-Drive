# Inky on iPhone

[Overview](../../README.md) · [Build guide](../BUILD.md) · [Assistant settings](../cloud-and-control.md)

These historical iPhone captures show earlier versions of Inky. The current assistant picker has ChatGPT and Muse. The build numbers identify the interface shown. Build 144 also exposes the provider’s transaction switch on the home screen.

## From setup to sharing

| Local VPN setup · 128 | On this iPhone · 133 | ChatGPT reply · 133 |
| :---: | :---: | :---: |
| ![Review the local VPN before connecting](setup.png) | ![Choose local processing from the wand](on-device.png) | ![Pause or stop a spoken answer](chatgpt.png) |

## A voice command in Calculator

“Open Calculator, clear it and enter 836.” In the build 138 test, Muse opened the app and entered the requested digits. The left image shows the test device’s automatic approval setting.

<p align="center">
  <img src="muse.png" width="36%" alt="Muse in Quiet mode with automatic approval enabled">
  &nbsp; &nbsp;
  <img src="calculator.png" width="36%" alt="Calculator displaying 836 while screen sharing is active">
</p>

The compact Dynamic Island shows the Muse character during sharing. This detail comes from build 133.

<p align="center"><img src="island.png" width="65%" alt="Muse character and screen recording indicator in the Dynamic Island"></p>

## Provider permissions

These read-only settings previews from build 140 show the difference between allowing cloud requests and authorizing actions. The OpenRouter example has no saved key, so its action controls are disabled.

| ChatGPT · Protection | OpenRouter · API access |
| :---: | :---: |
| <img src="protection.png" width="300" alt="ChatGPT label protection switch"> | <img src="openrouter.png" width="300" alt="OpenRouter key and separate action permissions"> |
