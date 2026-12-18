#!/usr/bin/env python3
"""Reproduce the offline renderer and its notices. Not needed to build or run."""

import argparse
import base64
import hashlib
import io
from pathlib import Path
import re
import tarfile
import urllib.request

OUT = Path(__file__).resolve().parents[1] / "Sources/LightAgent/Resources/Web/vendor"
# Versions and npm dist.integrity (SHA-512). Only the five dependencies in
# markdown-it's browser source map are redistributed; the CLI is excluded.
PACKAGES = {
    "katex": (
        "0.19.1",
        "jG8uKntjSEcm2EpQOh0XturpPuuC9r3Sq5HLHdsFdWZT27E672SF19QEi+of0/YeOy15lDgRhKvr5614uRrEfA==",
    ),
    "markdown-it": (
        "15.1.0",
        "E6taz2PK9J4gjjLUWLEbUO3l6wnlxUMY4rD221N9SQgusthhVyumVewMFdH+qSnIvD6y4Gq5pcEpIhUCeVnsCQ==",
    ),
    "entities": (
        "8.1.0",
        "kxL7msIffSuh9aaFAMD7rxAIuTRMAHMeBtgHW2yUdWw732ZNh4MehkF2gdjvtdmikkaIP9bFDDJOPlsvm7avrA==",
    ),
    "linkify-it": (
        "6.1.2",
        "cSnsAHdN6l53Dnq8OWZhivjOtShE/c39QDt891RYmA8KLN9Wt8szHE63V8Z7b2tTADnFnp5/i/Y07DHRzEUnTQ==",
    ),
    "mdurl": (
        "2.1.0",
        "1+HBaOx0zi/dQWht8rNv9MYf9qqpqL/kxI0hXImU6Y547zM6Sni8BQibt7ifgMcYtQg41ao3Ivd6cnSM86inpg==",
    ),
    "punycode.js": (
        "2.3.1",
        "uxFIHU0YlHYhDQtV4R9J6a52SLx28BCjT+4ieh7IGbgwVJWO+km431c4yRlREUAsAmt/uMjQUyQHNEPf0M39CA==",
    ),
    "uc.micro": (
        "3.0.0",
        "U3PppEkleoTnIfi8BozMx3yju3qc/L6SwqWo2Sw+54PX+PX0q9I+r1Um5HCmqD7n9VDX5/v3vQH/AjA6deDdtw==",
    ),
}
OFL_URL = "https://raw.githubusercontent.com/spdx/license-list-data/v3.27.0/text/OFL-1.1.txt"
OFL_SHA256 = "8eea8287e5876b539670cadb82e99f9a7afddec6f6730811be1daf25d2e9bcfd"


def download(url, algorithm, digest):
    with urllib.request.urlopen(url, timeout=30) as response:
        data = response.read()
    if algorithm(data).digest() != digest:
        raise ValueError(f"Checksum mismatch: {url}")
    return data


def renderer_files():
    files = {}
    notices = []
    for name, (version, digest) in PACKAGES.items():
        url = f"https://registry.npmjs.org/{name}/-/{name}-{version}.tgz"
        data = download(url, hashlib.sha512, base64.b64decode(digest, validate=True))
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as package:
            def read(path):
                return package.extractfile("package/" + path).read()

            if name == "katex":
                files["katex-LICENSE.txt"] = read("LICENSE")
                for path in package.getnames():
                    asset = path.removeprefix("package/dist/")
                    if asset in ("katex.min.js", "katex.min.css") or re.fullmatch(
                        r"fonts/KaTeX_[A-Za-z0-9_-]+\.woff2", asset
                    ):
                        files[asset] = read("dist/" + asset)
            elif name == "markdown-it":
                files["markdown-it-LICENSE.txt"] = read("LICENSE")
                files["markdown-it.min.js"] = read("dist/browser/markdown-it.umd.min.js")
            else:
                license_file = {"punycode.js": "LICENSE-MIT.txt", "uc.micro": "LICENSE.txt"}.get(name, "LICENSE")
                notices.append(f"{name}@{version}\n\n".encode() + read(license_file).strip())
    files["markdown-it-dependencies.txt"] = b"\n\n".join(notices) + b"\n"
    # Copyright and reserved font names from name ID 13 in the WOFF2 files.
    families = sorted({Path(path).stem.split("-")[0] for path in files if path.endswith(".woff2")})
    if not families or not {"katex.min.js", "katex.min.css"} <= files.keys():
        raise ValueError("Incomplete KaTeX package")
    header = (
        "Copyright (c) 2009-2010, Design Science, Inc. (<www.mathjax.org>)\n"
        "Copyright (c) 2014-2018 Khan Academy (<www.khanacademy.org>),\n"
        f"with Reserved Font Names {', '.join(families)}.\n\n"
        "This Font Software is licensed under the SIL Open Font License, Version 1.1.\n\n"
    )
    files["fonts/OFL.txt"] = header.encode() + download(OFL_URL, hashlib.sha256, bytes.fromhex(OFL_SHA256))
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="compare files without modifying the checkout")
    args = parser.parse_args()
    files = renderer_files()
    if args.check:
        existing = {path.relative_to(OUT).as_posix(): path.read_bytes() for path in OUT.rglob("*") if path.is_file()}
        changed = sorted(path for path in files.keys() | existing.keys() if files.get(path) != existing.get(path))
        if changed:
            raise SystemExit("Unexpected, changed or missing assets: " + ", ".join(changed))
    else:
        for name, data in files.items():
            dest = OUT / name
            dest.parent.mkdir(exist_ok=True, parents=True)
            dest.write_bytes(data)
    print(f"{'Verified' if args.check else 'Wrote'} {len(files)} renderer files")


if __name__ == "__main__":
    main()
