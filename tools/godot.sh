#!/usr/bin/env bash
#
# Resolve the Godot 4 binary and forward every argument to it.
#
#   bash tools/godot.sh --headless --path . --script res://tests/static_check.gd
#
# Set GODOT_BIN to override the search, for example when Godot is installed
# somewhere other than the Steam library:
#
#   GODOT_BIN=/Applications/Godot.app/Contents/MacOS/Godot bash tools/godot.sh --version
set -euo pipefail

# An explicit override must be honoured or reported; silently falling back to a
# different engine build would hide which binary produced a result.
if [[ -n "${GODOT_BIN:-}" ]]; then
	if [[ ! -x "$GODOT_BIN" ]]; then
		echo "tools/godot.sh: GODOT_BIN is set to '$GODOT_BIN', which is not an executable file." >&2
		exit 127
	fi
	exec "$GODOT_BIN" "$@"
fi

candidates=(
	"$HOME/Library/Application Support/Steam/steamapps/common/Godot Engine/Godot.app/Contents/MacOS/Godot"
	"$HOME/Applications/Godot Engine.app/Contents/MacOS/Godot"
	"/Applications/Godot.app/Contents/MacOS/Godot"
	"/Applications/Godot Engine.app/Contents/MacOS/Godot"
)

for candidate in "${candidates[@]}"; do
	if [[ -x "$candidate" ]]; then
		exec "$candidate" "$@"
	fi
done

if command -v godot >/dev/null 2>&1; then
	exec godot "$@"
fi

{
	echo "tools/godot.sh: no Godot 4 binary found."
	echo "Looked at:"
	for candidate in "${candidates[@]}"; do
		echo "  $candidate"
	done
	echo "  godot (on PATH)"
	echo "Set GODOT_BIN to the Godot binary and run again."
} >&2
exit 127
