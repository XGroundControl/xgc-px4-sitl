#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Resolve the approved immutable image from the Focal publisher or public XGroundControl."""
import json
from pathlib import Path
import re

MANIFEST = Path(__file__).resolve().parents[3] / "manifest"
IMAGE = "xgc-images/xgc-build-noble-simulation:1.0.1"
PUBLIC_PUBLISHER = "ghcr.io/xgroundcontrol"


def reference(spec):
    if set(spec) != {"architecture", "image"} or spec["architecture"] != "amd64":
        raise ValueError("Unexpected Noble builder identity")
    [focal] = re.findall(r"^docker_image: (ghcr\.io/[a-z0-9-]+)/\S+@sha256:[0-9a-f]{64}$",
                         (MANIFEST / "px4_runtime.yaml").read_text(), re.M)
    image = spec["image"]
    allowed = (focal, PUBLIC_PUBLISHER)
    if not isinstance(image, str) or not any(
        re.fullmatch(re.escape(pub + "/" + IMAGE) + r"@sha256:[0-9a-f]{64}", image)
        for pub in allowed
    ):
        raise ValueError("No reviewed Noble builder digest")
    return image


if __name__ == "__main__":
    path = MANIFEST / "noble-builder.json"
    try:
        if path.resolve(strict=True) != path:
            raise ValueError("Unexpected builder manifest path")
        print(reference(json.loads(path.read_text())))
    except (ValueError, OSError) as exc:
        raise SystemExit(str(exc)) from None
