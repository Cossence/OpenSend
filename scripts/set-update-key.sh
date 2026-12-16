#!/bin/bash
# Copies the update signing key from your Keychain to the GitHub secret the
# Release workflow uses. Run once, after `swift build`.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
"$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_keys" --account opensend -x "$DIR/key"
gh secret set SPARKLE_PRIVATE_KEY -R Cossence/OpenSend < "$DIR/key"
echo "Secret set. Also back the key up somewhere safe, such as a password manager."
