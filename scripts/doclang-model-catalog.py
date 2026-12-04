#!/usr/bin/env python3
"""Print the optional DocLang development catalog from converter asset receipts."""

import json
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "Packages/TractandaDocuments/Sources/TractandaDocumentConverter/Resources"
PROFILES = (
    ("granite-docling-v2-500m-mlx", "ibm-granite/granite-docling-v2-500m-mlx", "DocLang500MAssets.json"),
    ("granite-docling-v2-2b", "ibm-granite/granite-docling-v2-2b", "DocLang2BAssets.json"),
)


def main():
    artifacts = []
    for identifier, repository, filename in PROFILES:
        receipt = json.loads((RESOURCES / filename).read_text(encoding="utf-8"))
        artifacts.append({
            "identifier": identifier,
            "repository": repository,
            "revision": receipt["revision"],
            "files": [
                {"path": entry["file"], "size": entry["bytes"], "sha256": entry["sha256"]}
                for entry in receipt["files"]
            ],
        })
    print(json.dumps({"schemaVersion": 1, "artifacts": artifacts}, indent=2))


if __name__ == "__main__":
    main()
