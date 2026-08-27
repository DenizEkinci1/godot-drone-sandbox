#!/usr/bin/env bash
#
# Run a command inside this service's virtual environment, creating it on first
# use from requirements.txt.
#
#   bash services/helipad-detector/tools/venv.sh python -m pytest -q
#   bash services/helipad-detector/tools/venv.sh uvicorn app.main:app --reload
#
# The working directory is always the service root, so relative paths in the
# commands above mean the same thing wherever the script is invoked from. Set
# PYTHON_BIN to build the environment with a specific interpreter.
set -euo pipefail

SERVICE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV_DIR="$SERVICE_DIR/.venv"
PYTHON_BIN="${PYTHON_BIN:-python3}"

# The environment is rebuilt when it is missing, when requirements.txt has
# changed since it was built, or when a previous install was interrupted and
# left it unusable. Checking only that bin/python exists leaves a half-installed
# environment in place for good, and silently serves versions that no longer
# match the pins.
STAMP_FILE="$VENV_DIR/.requirements.sha256"
REQUIREMENTS="$SERVICE_DIR/requirements.txt"
want_stamp="$(shasum -a 256 "$REQUIREMENTS" | awk '{print $1}')"
have_stamp="$(cat "$STAMP_FILE" 2>/dev/null || true)"

needs_build=""
if [[ ! -x "$VENV_DIR/bin/python" ]]; then
	needs_build="the environment does not exist"
elif [[ "$want_stamp" != "$have_stamp" ]]; then
	needs_build="requirements.txt changed since the environment was built"
elif ! "$VENV_DIR/bin/python" -c "import cv2, fastapi, uvicorn, pytest, httpx, ultralytics; cv2.__version__; fastapi.__version__" >/dev/null 2>&1; then
	needs_build="the environment is missing packages, so a previous install did not finish"
fi

if [[ -n "$needs_build" ]]; then
	if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
		echo "venv.sh: no interpreter found at '$PYTHON_BIN'; set PYTHON_BIN and run again." >&2
		exit 127
	fi
	echo "venv.sh: rebuilding $VENV_DIR ($needs_build)" >&2
	rm -rf "$VENV_DIR"
	"$PYTHON_BIN" -m venv "$VENV_DIR"
	"$VENV_DIR/bin/python" -m pip install --quiet --upgrade pip
	"$VENV_DIR/bin/python" -m pip install --quiet -r "$REQUIREMENTS"
	printf '%s' "$want_stamp" > "$STAMP_FILE"
fi

cd "$SERVICE_DIR"
export PATH="$VENV_DIR/bin:$PATH"
export PYTHONPATH="$SERVICE_DIR${PYTHONPATH:+:$PYTHONPATH}"
exec "$@"
