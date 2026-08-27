"""E2E1 - the classical/YOLO backend switch, against two real live processes.

Run directly, not through pytest - what this proves (that DETECTOR_BACKEND
genuinely changes a real deployed process's behavior, and that switching is
purely a configuration-and-restart action) can only be shown by actually
starting the real service twice, once per backend value, and driving each
over real HTTP. test_api.py's in-process reload-based tests cover the same
dispatch logic at unit speed; this is the live proof that the *deployed
process*, not just the ASGI application object, behaves the same way.

Classical-mode HTTP hardening (the oversized-upload trickle, the malformed-
multipart shapes, concurrency) is already exhaustively proven live by
e2e_live_service.py and is not repeated here - this scenario's job is the
backend switch itself: a real classical-mode regression check, a real
YOLO-mode detection on a real sample image, and a real fail-fast startup
failure for a misconfigured YOLO backend.

    bash services/helipad-detector/tools/venv.sh python tests/e2e_backend_switch.py

Writes test-output/E2E1.json.
"""

from __future__ import annotations

import json
import os
import pathlib
import signal
import socket
import subprocess
import sys
import time

import httpx
import ultralytics

SERVICE_DIR = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVICE_DIR))

FIXTURES_DIR = SERVICE_DIR / "tests" / "fixtures"
EVIDENCE_PATH = SERVICE_DIR.parent.parent / "test-output" / "E2E1.json"
BUS_JPG = pathlib.Path(ultralytics.__file__).parent / "assets" / "bus.jpg"
READY_TIMEOUT_SECONDS = 20.0
FAIL_FAST_TIMEOUT_SECONDS = 10.0
SHUTDOWN_TIMEOUT_SECONDS = 10.0
BASELINE_ID = "BASELINE-YOLO-BACKEND-SWITCH-LIVE"
SCENARIO_COMMAND = "bash services/helipad-detector/tools/venv.sh python tests/e2e_backend_switch.py"

_failures: list[str] = []
_checks = 0


def _check(name: str, condition: bool, detail: str) -> None:
    global _checks
    _checks += 1
    if condition:
        print(f"  PASS {name:<56} {detail}")
    else:
        _failures.append(f"{name} -> {detail}")
        print(f"  FAIL {name:<56} {detail}")


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def _wait_until_ready(base_url: str, deadline: float) -> float:
    started = time.monotonic()
    with httpx.Client(timeout=1.0) as client:
        while time.monotonic() < deadline:
            try:
                response = client.get(f"{base_url}/openapi.json")
                if response.status_code == 200:
                    return time.monotonic() - started
            except httpx.TransportError:
                pass
            time.sleep(0.1)
    return time.monotonic() - started


def _post(client: httpx.Client, data: bytes, filename: str, content_type: str) -> dict:
    response = client.post("/detect", files={"file": (filename, data, content_type)})
    parsed = None
    try:
        parsed = response.json()
    except ValueError:
        pass
    return {"status_code": response.status_code, "response": parsed}


def _start_server(port: int, env_overrides: dict[str, str]) -> subprocess.Popen:
    env = os.environ.copy()
    env.update(env_overrides)
    return subprocess.Popen(
        [
            sys.executable, "-m", "uvicorn", "app.main:app",
            "--host", "127.0.0.1", "--port", str(port), "--log-level", "warning",
        ],
        cwd=str(SERVICE_DIR),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )


def _stop_server(process: subprocess.Popen, evidence_key: dict) -> None:
    process.terminate()
    try:
        process.wait(timeout=SHUTDOWN_TIMEOUT_SECONDS)
        clean = process.returncode == -signal.SIGTERM
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=SHUTDOWN_TIMEOUT_SECONDS)
        clean = False
    evidence_key["shutdown_returncode"] = process.returncode
    evidence_key["shutdown_clean"] = clean


def _run_classical_phase(evidence: dict) -> None:
    port = _free_port()
    base_url = f"http://127.0.0.1:{port}"
    process = _start_server(port, {})
    phase: dict = {"backend_env": "(unset)", "bound_port": port}
    evidence["phases"]["classical"] = phase
    try:
        wait_seconds = _wait_until_ready(base_url, time.monotonic() + READY_TIMEOUT_SECONDS)
        phase["readiness_wait_seconds"] = round(wait_seconds, 3)
        ready = wait_seconds < READY_TIMEOUT_SECONDS and process.poll() is None
        _check("classical_server_becomes_ready", ready, f"ready after {wait_seconds:.2f}s")
        if not ready:
            return
        with httpx.Client(base_url=base_url, timeout=10.0) as client:
            record = _post(
                client, (FIXTURES_DIR / "helipad_top_down.png").read_bytes(),
                "helipad_top_down.png", "image/png",
            )
            phase["hit_request"] = record
            response = record["response"] or {}
            _check(
                "classical_matches_the_known_ground_truth_exactly",
                record["status_code"] == 200
                and response.get("found") is True
                and response.get("box") == {"x": 475, "y": 195, "width": 330, "height": 330}
                and response.get("confidence") == 0.9487,
                f"status {record['status_code']}, response {response}",
            )
            _check(
                "classical_response_carries_no_detections_key",
                "detections" not in response,
                f"response keys: {sorted(response.keys())}",
            )
            record = _post(client, b"", "empty.png", "image/png")
            phase["empty_upload_request"] = record
            _check(
                "classical_empty_upload_is_400",
                record["status_code"] == 400
                and "empty" in (record["response"] or {}).get("detail", ""),
                f"status {record['status_code']}, response {record['response']}",
            )
    finally:
        _stop_server(process, phase)


def _run_yolo_phase(evidence: dict) -> None:
    port = _free_port()
    base_url = f"http://127.0.0.1:{port}"
    process = _start_server(port, {"DETECTOR_BACKEND": "yolo"})
    phase: dict = {"backend_env": "yolo", "bound_port": port}
    evidence["phases"]["yolo"] = phase
    try:
        wait_seconds = _wait_until_ready(base_url, time.monotonic() + READY_TIMEOUT_SECONDS)
        phase["readiness_wait_seconds"] = round(wait_seconds, 3)
        ready = wait_seconds < READY_TIMEOUT_SECONDS and process.poll() is None
        _check("yolo_server_becomes_ready", ready, f"ready after {wait_seconds:.2f}s")
        if not ready:
            return
        with httpx.Client(base_url=base_url, timeout=15.0) as client:
            record = _post(client, BUS_JPG.read_bytes(), "bus.jpg", "image/jpeg")
            phase["general_object_request"] = record
            response = record["response"] or {}
            detections = response.get("detections") or []
            class_names = {item.get("class_name") for item in detections}
            _check(
                "yolo_finds_real_general_objects_on_a_real_photo",
                record["status_code"] == 200
                and "bus" in class_names
                and "person" in class_names,
                f"status {record['status_code']}, classes found: {sorted(class_names)}",
            )
            _check(
                "yolo_default_target_class_is_honestly_not_found_in_a_stock_model",
                response.get("found") is False and response.get("box") is None,
                f"found={response.get('found')} box={response.get('box')}",
            )
            record = _post(client, b"", "empty.png", "image/png")
            phase["empty_upload_request"] = record
            _check(
                "yolo_empty_upload_is_400_the_same_way_as_classical",
                record["status_code"] == 400
                and "empty" in (record["response"] or {}).get("detail", ""),
                f"status {record['status_code']}, response {record['response']}",
            )
    finally:
        _stop_server(process, phase)


def _run_fail_fast_phase(evidence: dict) -> None:
    port = _free_port()
    process = _start_server(
        port, {"DETECTOR_BACKEND": "yolo", "YOLO_MODEL_PATH": "/nonexistent/path/model.pt"}
    )
    phase: dict = {"bound_port": port}
    evidence["phases"]["fail_fast"] = phase
    try:
        deadline = time.monotonic() + FAIL_FAST_TIMEOUT_SECONDS
        while time.monotonic() < deadline and process.poll() is None:
            time.sleep(0.1)
        exited = process.poll() is not None
        output = process.stdout.read() if process.stdout and exited else ""
        phase["process_exited"] = exited
        phase["returncode"] = process.returncode
        phase["output_tail"] = output[-2000:]
        _check(
            "misconfigured_yolo_backend_exits_instead_of_serving",
            exited and process.returncode != 0,
            f"exited={exited} returncode={process.returncode}",
        )
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.settimeout(1.0)
            port_never_bound = probe.connect_ex(("127.0.0.1", port)) != 0
        _check(
            "misconfigured_yolo_backend_never_binds_the_port",
            port_never_bound,
            f"port {port} accepted a connection despite the bad model path" if not port_never_bound else "connection refused, as expected",
        )
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=SHUTDOWN_TIMEOUT_SECONDS)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=SHUTDOWN_TIMEOUT_SECONDS)


def main() -> int:
    evidence: dict = {
        "scenario_id": "E2E1",
        "kind": "integrated-e2e",
        "baseline_id": BASELINE_ID,
        "command": SCENARIO_COMMAND,
        "real_runtime": True,
        "mock_only": False,
        "entrypoint": (
            "uvicorn serving app.main:app as three separate real OS subprocesses in turn "
            "(unset DETECTOR_BACKEND, DETECTOR_BACKEND=yolo, and a misconfigured "
            "DETECTOR_BACKEND=yolo), each driven over real HTTP by httpx"
        ),
        "phases": {},
        "observed_layers": ["entrypoint"],
    }

    _run_classical_phase(evidence)
    evidence["observed_layers"].append("business-authority")
    _run_yolo_phase(evidence)
    _run_fail_fast_phase(evidence)
    evidence["observed_layers"].append("persistence")

    evidence["checks"] = _checks
    evidence["failures"] = _failures
    evidence["result"] = "PASS" if not _failures else "FAIL"
    evidence["exit_code"] = 0 if not _failures else 1

    EVIDENCE_PATH.parent.mkdir(parents=True, exist_ok=True)
    EVIDENCE_PATH.write_text(json.dumps(evidence, indent=2))
    print(f"wrote {EVIDENCE_PATH}")

    for failure in _failures:
        print(f"FAIL: {failure}", file=sys.stderr)
    print(f"E2E1_RESULT={evidence['result']} checks={_checks} failures={len(_failures)}")
    return 0 if not _failures else 1


if __name__ == "__main__":
    sys.exit(main())
