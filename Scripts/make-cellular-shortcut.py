#!/usr/bin/env python3
"""Create a signed SkyMuse Cellular VPN shortcut from the built iPhone app."""

import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

SHORTCUT_NAME = "SkyMuse Cellular VPN"


def action(identifier, **parameters):
    return {"WFWorkflowActionIdentifier": identifier, "WFWorkflowActionParameters": parameters}


def workflow(app):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    bundle = info["CFBundleIdentifier"]
    tunnel = app / "PlugIns/SkyMuseTunnel.appex/Info.plist"
    if not tunnel.is_file():
        raise ValueError("Build SkyMuse with its own VPN extension first.")
    provider = plistlib.loads(tunnel.read_bytes())
    if (provider["CFBundleIdentifier"] != bundle + ".tunnel" or
            provider["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.networkextension.packet-tunnel"):
        raise ValueError("The embedded VPN does not match the selected SkyMuse app.")
    metadata = json.loads((app / "Metadata.appintents/extract.actionsdata").read_bytes())
    intent = metadata["actions"].get("ConnectSkyMuseVPNOfflineIntent", {}).get("identifier")
    if not intent:
        raise ValueError("Rebuild SkyMuse with the built-in VPN offline action first.")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    signature = subprocess.check_output(
        ["codesign", "-dv", app], stderr=subprocess.STDOUT, text=True
    )
    fields = dict(line.split("=", 1) for line in signature.splitlines() if "=" in line)
    if fields["Identifier"] != bundle or fields["TeamIdentifier"] == "not set":
        raise ValueError("Build and sign the SkyMuse iPhone app first.")
    descriptor = {
        "TeamIdentifier": fields["TeamIdentifier"],
        "BundleIdentifier": bundle,
        "Name": info["CFBundleDisplayName"],
        "AppIntentIdentifier": intent,
    }
    cellular = "is.workflow.actions.cellulardata.set"
    return {
        "WFWorkflowName": SHORTCUT_NAME,
        "WFWorkflowClientVersion": "5114.0.8.3",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {"WFWorkflowIconGlyphNumber": 61440, "WFWorkflowIconStartColor": 3031607807},
        "WFWorkflowTypes": [],
        "WFWorkflowImportQuestions": [],
        "WFWorkflowActions": [
            action(cellular, OnValue=False),
            action(f"{bundle}.{intent}", AppIntentDescriptor=descriptor),
            action(cellular, OnValue=True),
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output_directory", type=Path)
    parser.add_argument("--app", type=Path, default=Path(__file__).resolve().parents[1]
                        / ".build/dd/Build/Products/Owned-iphoneos/CellUseDemo.app")
    args = parser.parse_args()
    data = workflow(args.app)
    output = args.output_directory / (SHORTCUT_NAME + ".shortcut")
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory) / output.name
        source.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
        subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", source,
                        "--output", output], check=True)
    print(output)


if __name__ == "__main__":
    main()
