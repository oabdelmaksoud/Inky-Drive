# Sources and attribution

SkyPhone-Muse is a derivative combination of two Apache 2.0 projects.
No upstream code is vendored in this repository yet; when code is ported,
the file-level provenance will be recorded here and upstream license /
NOTICE files will be carried with it.

| Project | Repo | License | Used for |
|---|---|---|---|
| MuseDive for iPhone | https://github.com/notef-neighbor/musedive-iphone | Apache 2.0 | Muse gadget link (Noise pairing, SDK token), `phone.*` command surface, plan executor (`ADVPILOT 1` format, verified / not_verified / blocked), OCR screen reading, keyboard-extension typing bridge |
| SkyPhone (skydive-ios) | https://github.com/JuanQuenga/skydive-ios (also fork: https://github.com/anandx/skydive-ios) | Apache 2.0 | iOS 27 Device Hub pairing + developer-image personalization, embedded tunnel (Network Extension), screenshot capture pipeline, touch delivery |
| cell-use / DeviceHub / idevice / WebRTC | credited in skydive-ios README | per upstream | Underlying device-channel libraries SkyPhone builds on |

Both upstreams are independent community projects with no affiliation
with or endorsement by Meta, OpenAI, or Apple.
