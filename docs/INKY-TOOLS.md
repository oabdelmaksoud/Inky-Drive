# Inky tools

While Inky is idle, tap the stack beside Settings or use **Open Inky tools** in Shortcuts. The shortcut requires device authentication. Both open **Connection diagnostics** without starting a session or changing the selected assistant.

## Before sharing

**Before sharing** checks saved setup, permissions, the network path, VPN status and device conditions. Refresh after changing Settings. A saved account or pairing still needs a live check at startup.

If Inky’s VPN drops during startup, Inky can retry the existing enabled profile once. When no other tunnel interfaces are active, the usual single-profile recovery applies. If other tunnel interfaces are active, Inky requires the same set it saw alongside its working VPN, checks again after a short wait and verifies that the peer still routes over Wi-Fi or cellular. If these checks fail, use **Reconnect** after checking your network.
