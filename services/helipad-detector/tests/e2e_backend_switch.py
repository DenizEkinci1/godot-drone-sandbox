"""E2E1 - the classical/YOLO backend switch, against three real live processes
and one that refuses to start.

Run directly, not through pytest - what this proves (that DETECTOR_BACKEND and
YOLO_TARGET_CLASS_NAME genuinely change a real deployed process's behavior, and
that switching is purely a configuration-and-restart action) can only be shown
by actually starting the real service once per backend value and once more
aimed at a non-default target class, and driving each over real HTTP.
test_api.py's in-process reload-based tests cover the same dispatch logic at
unit speed; this is the live proof that the *deployed process*, not just the
ASGI application object, behaves the same way.

Classical-mode HTTP hardening (the oversized-upload trickle, the malformed-
multipart shapes, concurrency) is already exhaustively proven live by
e2e_live_service.py and is not repeated here - this scenario's job is the
backend switch itself: a real classical-mode regression check, a real
YOLO-mode detection on a real sample image, a real YOLO process aimed at a
non-default class proving the declared target follows configuration rather
than being a constant, and a real fail-fast startup failure for a
misconfigured YOLO backend.

    bash services/helipad-detector/tools/venv.sh python tests/e2e_backend_switch.py

Writes test-output/E2E1.json.
"""

from __future__ import annotations

import argparse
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
EVIDENCE_DIR = SERVICE_DIR.parent.parent / "test-output"
#: Default artifact name. The yolo-detection-mode contract binds
#: test-output/E2E1.json and reproduces it with this script's flagless
#: command, so the default has to stay exactly that. Four commands in this
#: repository write that one path, which is fine while each runs alone and is
#: not while two share a parallel lane - so --evidence-name lets a caller that
#: only wants the checks stop overwriting somebody else's proof.
DEFAULT_EVIDENCE_NAME = "E2E1.json"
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
                and response.get("confidence") == 1.0,
                f"status {record['status_code']}, response {response}",
            )
            _check(
                "classical_response_carries_its_own_detections",
                response.get("detections")
                == [
                    {
                        "class_name": "helipad",
                        "confidence": 1.0,
                        "box": {"x": 475, "y": 195, "width": 330, "height": 330},
                    }
                ],
                f"detections: {response.get('detections')}",
            )
            _check(
                "classical_response_carries_nothing_else",
                sorted(response.keys())
                == ["box", "confidence", "detections", "found", "target_class_name"],
                f"response keys: {sorted(response.keys())}",
            )
            _check(
                "classical_declares_helipad_as_its_landing_target",
                response.get("target_class_name") == "helipad",
                f"target_class_name: {response.get('target_class_name')}",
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
            _check(
                "yolo_response_carries_nothing_else",
                sorted(response.keys())
                == ["box", "confidence", "detections", "found", "target_class_name"],
                f"response keys: {sorted(response.keys())}",
            )
            _check(
                "yolo_declares_its_configured_target_by_default",
                response.get("target_class_name") == "helipad",
                f"target_class_name: {response.get('target_class_name')}",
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


def _run_configured_target_phase(evidence: dict) -> None:
    """The declared target follows configuration, over a real wire.

    This is the only place in the repository where that can be shown. The
    classical backend has no class vocabulary, so its declaration is a constant
    and asserting it proves nothing about configurability; the in-process test
    in test_api.py monkeypatches both the settings and the detector, so it
    never crosses HTTP. Here a real YOLO subprocess is started aimed at "bus",
    a real photo of a bus is posted to it, and the answer is read off the wire.

    It also closes the loop the whole target_class_name field exists for. The
    Godot client filters detections on this declared value, so a service aimed
    at bus must report found=true with a bus box - the exact case that
    published nothing at all while the client held its own hardcoded constant.
    """

    port = _free_port()
    base_url = f"http://127.0.0.1:{port}"
    process = _start_server(
        port, {"DETECTOR_BACKEND": "yolo", "YOLO_TARGET_CLASS_NAME": "bus"}
    )
    phase: dict = {"backend_env": "yolo", "target_class_env": "bus", "bound_port": port}
    evidence["phases"]["configured_target"] = phase
    try:
        wait_seconds = _wait_until_ready(base_url, time.monotonic() + READY_TIMEOUT_SECONDS)
        phase["readiness_wait_seconds"] = round(wait_seconds, 3)
        ready = wait_seconds < READY_TIMEOUT_SECONDS and process.poll() is None
        _check("configured_target_server_becomes_ready", ready, f"ready after {wait_seconds:.2f}s")
        if not ready:
            return
        with httpx.Client(base_url=base_url, timeout=15.0) as client:
            record = _post(client, BUS_JPG.read_bytes(), "bus.jpg", "image/jpeg")
            phase["configured_target_request"] = record
            response = record["response"] or {}
            _check(
                "the_declared_target_follows_the_configuration_over_the_wire",
                record["status_code"] == 200
                and response.get("target_class_name") == "bus",
                f"status {record['status_code']}, "
                f"target_class_name: {response.get('target_class_name')}",
            )
            _check(
                "a_service_aimed_at_bus_actually_finds_one",
                response.get("found") is True and response.get("box") is not None,
                f"found={response.get('found')} box={response.get('box')}",
            )
            declared = response.get("target_class_name")
            landable = [
                item
                for item in (response.get("detections") or [])
                if item.get("class_name") == declared
            ]
            _check(
                "filtering_on_the_declaration_yields_the_thing_it_named",
                len(landable) >= 1
                and all(item.get("box") for item in landable),
                f"declared={declared}, items matching it: {len(landable)}",
            )
    finally:
        _stop_server(process, phase)


def _run_fail_fast_phase(
    evidence: dict,
    *,
    key: str = "fail_fast",
    env: dict[str, str] | None = None,
    label: str = "misconfigured_yolo_backend",
    expect_in_output: str = "",
) -> None:
    """One real misconfiguration, started for real, expected not to serve.

    Parameterised over the misconfiguration because there are now two of them
    and a startup guard that is only exercised with a fake model object in a
    unit test is not a startup guard that has been shown to work. The target
    class is checked against the loaded model's vocabulary only when an
    operator set YOLO_TARGET_CLASS_NAME explicitly - the default is the
    documented stock-model state, not a misconfiguration - so this phase has to
    set it explicitly to reach the guard at all.
    """

    port = _free_port()
    process = _start_server(
        port,
        env
        or {"DETECTOR_BACKEND": "yolo", "YOLO_MODEL_PATH": "/nonexistent/path/model.pt"},
    )
    phase: dict = {"bound_port": port}
    evidence["phases"][key] = phase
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
            f"{label}_exits_instead_of_serving",
            exited and process.returncode != 0,
            f"exited={exited} returncode={process.returncode}",
        )
        if expect_in_output:
            _check(
                f"{label}_says_why",
                expect_in_output in output,
                f"{expect_in_output!r} in startup output: {expect_in_output in output}",
            )
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.settimeout(1.0)
            port_never_bound = probe.connect_ex(("127.0.0.1", port)) != 0
        _check(
            f"{label}_never_binds_the_port",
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


def _actual_command() -> str:
    """The invocation that produced this artifact, flags and all.

    The same rule e2e_live_service.py states: recording SCENARIO_COMMAND
    unconditionally would have a run written under --evidence-name claim to be
    the flagless run - and the flagless run writes the sealed E2E1.json, so
    reproducing the recorded command would overwrite a different contract's
    proof instead of regenerating this artifact.
    """
    flags = " ".join(sys.argv[1:])
    return SCENARIO_COMMAND + (f" {flags}" if flags else "")


def _requested_output() -> tuple[pathlib.Path, str]:
    """Where to write, and under which scenario id.

    Mirrors e2e_live_service.py, and for the same reason: this script's own
    artifact is bound by a sealed contract, so its default must not move, while
    a gate that runs it purely as a check needs somewhere else to put the file.
    """
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument(
        "--evidence-name",
        default=DEFAULT_EVIDENCE_NAME,
        help="artifact filename under test-output/ (default: E2E1.json)",
    )
    parser.add_argument(
        "--scenario-id",
        default="E2E1",
        help="scenario id recorded in the artifact (default: E2E1)",
    )
    args = parser.parse_args()
    return EVIDENCE_DIR / args.evidence_name, args.scenario_id


def main() -> int:
    output_path, scenario_id = _requested_output()
    evidence: dict = {
        "scenario_id": scenario_id,
        "kind": "integrated-e2e",
        "baseline_id": BASELINE_ID,
        "command": _actual_command(),
        "real_runtime": True,
        "mock_only": False,
        "entrypoint": (
            "uvicorn serving app.main:app as five separate real OS subprocesses in turn "
            "(unset DETECTOR_BACKEND, DETECTOR_BACKEND=yolo, DETECTOR_BACKEND=yolo with "
            "YOLO_TARGET_CLASS_NAME=bus, DETECTOR_BACKEND=yolo with a bad YOLO_MODEL_PATH, "
            "and DETECTOR_BACKEND=yolo with YOLO_TARGET_CLASS_NAME=buss), the first three "
            "driven over real HTTP by httpx and the last two expected never to bind"
        ),
        "phases": {},
        "observed_layers": ["entrypoint"],
    }

    _run_classical_phase(evidence)
    evidence["observed_layers"].append("business-authority")
    _run_yolo_phase(evidence)
    _run_configured_target_phase(evidence)
    _run_fail_fast_phase(evidence)
    # The second real misconfiguration: a target class the loaded model can
    # never report. Explicitly set, because the default is exempt by design.
    _run_fail_fast_phase(
        evidence,
        key="fail_fast_unknown_target",
        env={"DETECTOR_BACKEND": "yolo", "YOLO_TARGET_CLASS_NAME": "buss"},
        label="yolo_backend_aimed_at_a_class_the_model_cannot_report",
        expect_in_output="could never be found",
    )
    evidence["observed_layers"].append("persistence")

    evidence["checks"] = _checks
    evidence["failures"] = _failures
    evidence["result"] = "PASS" if not _failures else "FAIL"
    evidence["exit_code"] = 0 if not _failures else 1

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(evidence, indent=2))
    print(f"wrote {output_path}")

    for failure in _failures:
        print(f"FAIL: {failure}", file=sys.stderr)
    # Named for the scenario this run IS, not for the default one. A run writing
    # FG4.json while announcing E2E1_RESULT would have a reader grepping for the
    # wrong line and, worse, crediting this result to somebody else's proof.
    print(f"{scenario_id}_RESULT={evidence['result']} checks={_checks} failures={len(_failures)}")
    return 0 if not _failures else 1


if __name__ == "__main__":
    sys.exit(main())
