"""E2E1 - the service as a real OS process, driven over real HTTP.

Run directly, not through pytest - the contract's registered command for this
scenario is a plain script invocation, because what this proves (the process
starts, binds a port, serves, and shuts down) is exactly what an in-process
ASGI transport test like test_api.py cannot demonstrate: FG2 proves the
application object behaves correctly, this proves the deployed *process* does.

    bash services/helipad-detector/tools/venv.sh python tests/e2e_live_service.py

Writes test-output/E2E1.json: versions, the bound port, the readiness
wait, every request with its status code and parsed response, the computed
intersection over union per positive fixture, and the shutdown result.
"""

from __future__ import annotations

import concurrent.futures
import argparse
import json
import pathlib
import signal
import socket
import subprocess
import sys
import time

import cv2
import fastapi
import httpx
import numpy as np
import uvicorn

SERVICE_DIR = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVICE_DIR))

from app.detector import DetectorSettings  # noqa: E402
from tests import synthetic  # noqa: E402

FIXTURES_DIR = SERVICE_DIR / "tests" / "fixtures"
EVIDENCE_DIR = SERVICE_DIR.parent.parent / "test-output"
#: Default artifact name. Five sealed contracts in this repository bind
#: test-output/E2E1.json, and four different commands write it:
#: fpv_scenario.gd, helipad_detection_scenario.gd, e2e_backend_switch.py and
#: this script. Every task so far has called its
#: primary scenario E2E1. Only the helipad-detector contract is bound to what
#: THIS script writes, so this default exists to keep that contract's own
#: command reproducing exactly what it is bound to; --evidence-name lets any
#: other caller stop racing the rest.
DEFAULT_EVIDENCE_NAME = "E2E1.json"
MIN_IOU = 0.5
READY_TIMEOUT_SECONDS = 20.0
SHUTDOWN_TIMEOUT_SECONDS = 10.0
BASELINE_ID = "BASELINE-LIVE-SERVICE"
SCENARIO_COMMAND = (
    "bash services/helipad-detector/tools/venv.sh python tests/e2e_live_service.py"
)
CONCURRENT_REQUEST_COUNT = 100

_failures: list[str] = []
_checks = 0


def _check(name: str, condition: bool, detail: str) -> None:
    global _checks
    _checks += 1
    if condition:
        print(f"  PASS {name:<50} {detail}")
    else:
        _failures.append(f"{name} -> {detail}")
        print(f"  FAIL {name:<50} {detail}")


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


def _ground_truth() -> dict:
    path = FIXTURES_DIR / "ground_truth.json"
    assert path.exists(), f"the committed ground truth is missing: {path}"
    return json.loads(path.read_text())


def _post(client: httpx.Client, data: bytes, filename: str, content_type: str) -> dict:
    response = client.post(
        "/detect", files={"file": (filename, data, content_type)}
    )
    parsed = None
    try:
        parsed = response.json()
    except ValueError:
        pass
    return {"status_code": response.status_code, "response": parsed}


def _check_oversized_upload_is_stopped_early(host: str, port: int, evidence: dict) -> None:
    """A raw-socket adversary, because httpx cannot ask "did it stop reading early?"

    Every other 400 check in this file goes through httpx.Client, which hands
    a complete, already-in-memory body to the server - it cannot tell "rejected
    after receiving everything" apart from "rejected after receiving only the
    bound", because both look identical from that side. Only a client that
    controls delivery of the bytes itself, and watches for the response
    arriving before it finishes sending, can prove the ceiling actually stops
    the read rather than just labelling an already-fully-received body.

    This is exactly how the cumulative branch review caught the gap this
    guards against: main.py used to declare an UploadFile parameter, which
    FastAPI resolves by calling Request.form() before the route body runs at
    all - and Starlette's own multipart size guard, max_part_size, checks
    plain form fields, never file parts, which are queued to a
    SpooledTemporaryFile with no limit. A trickled 20 MiB upload against an
    8 MiB ceiling was received in full before any of this service's guards
    ran. Fixed by reading the raw body directly, bounded, before any
    multipart parsing starts.
    """
    settings = DetectorSettings()
    limit = settings.max_upload_bytes
    total_file_bytes = limit * 3
    chunk = b"\x00" * (1024 * 1024)
    boundary = b"----e2e1oversizedtrickle"
    prefix = (
        b"--" + boundary + b'\r\nContent-Disposition: form-data; name="file"; '
        b'filename="big.png"\r\nContent-Type: image/png\r\n\r\n'
    )
    suffix = b"\r\n--" + boundary + b"--\r\n"
    body_len = len(prefix) + total_file_bytes + len(suffix)
    request_headers = (
        f"POST /detect HTTP/1.1\r\nHost: {host}:{port}\r\n"
        f"Content-Type: multipart/form-data; boundary={boundary.decode()}\r\n"
        f"Content-Length: {body_len}\r\nConnection: close\r\n\r\n"
    ).encode()

    sock = socket.create_connection((host, port), timeout=5)
    sock.settimeout(0.5)
    sent = 0
    response = b""
    try:
        sock.sendall(request_headers)
        sock.sendall(prefix)
        while sent < total_file_bytes:
            try:
                sock.sendall(chunk)
                sent += len(chunk)
            except OSError:
                break
            try:
                while True:
                    more = sock.recv(4096)
                    if not more:
                        break
                    response += more
            except socket.timeout:
                pass
            except OSError:
                # A fast rejection can close (even reset) the connection
                # before this loop gets back around to sending the next
                # chunk - a live outcome of the fix under test, not a script
                # bug, and whatever arrived before the reset is still read.
                break
            if response:
                break
        try:
            while True:
                more = sock.recv(4096)
                if not more:
                    break
                response += more
        except (socket.timeout, OSError):
            pass
    finally:
        sock.close()

    body_start = response.find(b"\r\n\r\n")
    response_body = response[body_start + 4 :] if body_start != -1 else b""
    status_line = response.split(b"\r\n", 1)[0].decode(errors="replace") if response else ""

    evidence["requests"]["oversized_trickle_raw_socket"] = {
        "bytes_sent_of_file_content": sent,
        "file_content_ceiling": limit,
        "total_file_bytes_attempted": total_file_bytes,
        "status_line": status_line,
        "response_body": response_body.decode(errors="replace"),
    }
    _check(
        "oversized_upload_stops_reading_before_full_receipt",
        0 < sent < limit * 1.5,
        f"sent {sent} of {total_file_bytes} attempted file-content bytes before the server "
        f"responded (ceiling {limit}) - full receipt would be {total_file_bytes}",
    )
    _check(
        "oversized_upload_over_raw_socket_is_400_with_the_byte_limit_reason",
        status_line.startswith("HTTP/1.1 400") and b"byte limit" in response_body,
        f"status line {status_line!r}, body {response_body!r}",
    )


def _check_concurrent_requests_do_not_leak_state(base_url: str, evidence: dict) -> None:
    """Fire genuinely concurrent requests and confirm no cross-request state leak.

    Invariant 6 claims detect_helipad is a pure function over its input bytes
    with no shared mutable state; sequential requests earlier in this script
    cannot falsify that, since a global accidentally mutated by one request
    and read by the next would still look correct if nothing else was ever
    in flight at the same time. This fires a real mix of hit/miss fixtures
    through the real HTTP server at once and checks that every response
    still matches the fixture that produced it - which also stands as this
    service's evidence for the "persistence" layer: it has no database, so
    the property that matters here is that no request's outcome persists
    into (leaks into) another's.
    """
    hit_bytes = (FIXTURES_DIR / "helipad_top_down.png").read_bytes()
    miss_bytes = (FIXTURES_DIR / "chase_no_helipad.png").read_bytes()

    def _one(index: int) -> tuple[int, bool, dict]:
        is_hit = index % 2 == 0
        data = hit_bytes if is_hit else miss_bytes
        with httpx.Client(base_url=base_url, timeout=15.0) as client:
            record = _post(client, data, f"concurrent_{index}.png", "image/png")
        return index, is_hit, record

    results: list[tuple[int, bool, dict]] = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=CONCURRENT_REQUEST_COUNT) as pool:
        for outcome in pool.map(_one, range(CONCURRENT_REQUEST_COUNT)):
            results.append(outcome)

    mismatches = [
        {"index": index, "expected_found": is_hit, "record": record}
        for index, is_hit, record in results
        if record["status_code"] != 200
        or record["response"] is None
        or record["response"].get("found") != is_hit
    ]
    evidence["requests"]["concurrent_mixed_load"] = {
        "total_requests": CONCURRENT_REQUEST_COUNT,
        "mismatches": len(mismatches),
        "mismatch_detail": mismatches[:5],
    }
    _check(
        "concurrent_requests_show_no_cross_request_state_leak",
        not mismatches,
        f"{CONCURRENT_REQUEST_COUNT} concurrent requests, alternating hit/miss fixtures, "
        f"{len(mismatches)} mismatches",
    )
    evidence["observed_layers"].append("persistence")



def _check_several_markers_arrive_over_real_http(
    client: httpx.Client, evidence: dict
) -> None:
    """Four markers in one frame, over the wire, as the Godot client sees it.

    The unit suite already proves the detector finds all four. What only a live
    process can show is that they survive the response model: every item is a
    nested DetectionItem holding a nested BoxResponse, and a serialisation
    mistake in that nesting would drop or flatten the array while every
    in-process test kept passing.
    """
    image, grounds = synthetic.render_helipads(
        [((200, 200), 90), ((650, 250), 60), ((300, 680), 110), ((700, 700), 75)]
    )
    record = _post(
        client, synthetic.encode_png(image), "four_helipads.png", "image/png"
    )
    evidence["requests"]["four_helipads"] = record
    body = record["response"] or {}
    detections = body.get("detections")

    _check(
        "a_multi_marker_frame_is_answered",
        record["status_code"] == 200 and body.get("found") is True,
        f"status {record['status_code']}, response {body}",
    )
    _check(
        "the_live_response_carries_a_detections_array",
        isinstance(detections, list),
        f"detections is {type(detections).__name__}: {detections!r}",
    )
    if not isinstance(detections, list):
        return

    _check(
        "every_marker_in_the_frame_is_reported",
        len(detections) == len(grounds),
        f"{len(detections)} detections for {len(grounds)} markers: "
        f"{[d.get('box') for d in detections]}",
    )
    _check(
        "each_reported_marker_is_named_a_helipad",
        all(item.get("class_name") == "helipad" for item in detections),
        f"class names {[item.get('class_name') for item in detections]}",
    )
    # This scenario's declared coverage is "matching what the Godot client
    # actually receives", and that client now refuses outright any response
    # that does not say which class it was looking for. Without this check the
    # service could stop declaring it and every gate here would stay green
    # while the game went blind.
    _check(
        "the_live_response_declares_which_class_it_was_looking_for",
        body.get("target_class_name") == "helipad"
        and all(
            item.get("class_name") == body.get("target_class_name")
            for item in detections
        ),
        f"target_class_name: {body.get('target_class_name')!r}",
    )

    # Every ground-truth marker is matched by exactly one reported box, which is
    # what "all of them" means - four boxes piled on one marker would satisfy a
    # count on its own.
    matched = []
    for ground in grounds:
        overlapping = [
            item
            for item in detections
            if item.get("box")
            and synthetic.intersection_over_union(
                ground.as_tuple(),
                (
                    item["box"]["x"], item["box"]["y"],
                    item["box"]["width"], item["box"]["height"],
                ),
            )
            >= MIN_IOU
        ]
        matched.append(len(overlapping))
    evidence["multi_marker_matches"] = matched
    _check(
        "each_marker_is_matched_by_exactly_one_reported_box",
        matched == [1] * len(grounds),
        f"matches per marker: {matched}",
    )

    # Ranking is deliberately NOT asserted here. Every marker in this fixture
    # scores exactly 1.0, and against equal keys a stable sort is identical in
    # both directions - the check would pass with the ordering reversed. The
    # unit suite covers ranking properly, on radii measured to score
    # differently (110 -> 1.000000, 28 -> 0.979140, 18 -> 0.829120). What this
    # live request adds is that all four survive the response model at all.
    _check(
        "the_headline_answer_is_one_of_the_reported_detections",
        body.get("box") in [item.get("box") for item in detections],
        f"headline box {body.get('box')} against {[i.get('box') for i in detections]}",
    )


def _run(base_url: str, host: str, port: int, evidence: dict) -> None:
    truth = _ground_truth()
    settings = DetectorSettings()

    _check_oversized_upload_is_stopped_early(host, port, evidence)

    with httpx.Client(base_url=base_url, timeout=10.0) as client:
        record = _post(
            client,
            (FIXTURES_DIR / "helipad_top_down.png").read_bytes(),
            "helipad_top_down.png",
            "image/png",
        )
        evidence["requests"]["helipad_top_down"] = record
        _check(
            "top_down_marker_is_found",
            record["status_code"] == 200 and record["response"] is not None and record["response"].get("found") is True,
            f"status {record['status_code']}, response {record['response']}",
        )
        if record["response"] and record["response"].get("box"):
            box = record["response"]["box"]
            reported = (box["x"], box["y"], box["width"], box["height"])
            ground = truth["helipad_top_down.png"]["box"]
            iou = synthetic.intersection_over_union(
                (ground["x"], ground["y"], ground["width"], ground["height"]), reported
            )
            evidence["intersection_over_union"]["helipad_top_down.png"] = iou
            _check(
                "top_down_box_overlaps_ground_truth",
                iou >= MIN_IOU,
                f"IoU {iou:.4f} against a {MIN_IOU} bar, box {reported} vs ground truth {ground}",
            )
        else:
            _check("top_down_box_overlaps_ground_truth", False, "no box in response to measure")

        _check_several_markers_arrive_over_real_http(client, evidence)

        for filename in ("chase_no_helipad.png", "fpv_panel_no_helipad.png"):
            record = _post(client, (FIXTURES_DIR / filename).read_bytes(), filename, "image/png")
            evidence["requests"][filename] = record
            _check(
                f"{filename}_reports_absent",
                record["status_code"] == 200
                and record["response"] is not None
                and record["response"].get("found") is False
                and record["response"].get("box") is None,
                f"status {record['status_code']}, response {record['response']}",
            )
        evidence["observed_layers"].append("business-authority")

        record = _post(client, b"", "empty.png", "image/png")
        evidence["requests"]["empty_upload"] = record
        _check(
            "empty_upload_is_400",
            record["status_code"] == 400,
            f"status {record['status_code']}, response {record['response']}",
        )

        oversized = b"\x89PNG\r\n\x1a\n" + b"\x00" * settings.max_upload_bytes
        record = _post(client, oversized, "oversized.png", "image/png")
        evidence["requests"]["oversized_upload"] = record
        _check(
            "oversized_upload_is_400",
            record["status_code"] == 400,
            f"status {record['status_code']}, response {record['response']}",
        )

        record = _post(client, b"hello world", "notes.txt", "text/plain")
        evidence["requests"]["unsupported_content_type"] = record
        _check(
            "unsupported_content_type_is_400",
            record["status_code"] == 400,
            f"status {record['status_code']}, response {record['response']}",
        )

        record = _post(client, b"this is not an image", "garbage.png", "image/png")
        evidence["requests"]["undecodable_bytes"] = record
        _check(
            "undecodable_bytes_is_400",
            record["status_code"] == 400,
            f"status {record['status_code']}, response {record['response']}",
        )

    _check_concurrent_requests_do_not_leak_state(base_url, evidence)


def _reraise_as_system_exit(signum: int, _frame: object) -> None:
    """Give SIGTERM the same fate as SIGINT: an exception the try/finally sees.

    Python's default SIGINT disposition already raises KeyboardInterrupt,
    which is why the finally block below stops the uvicorn child on Ctrl-C
    with no code of its own. SIGTERM has no such default - Python terminates
    immediately - so without this handler a plain `kill <pid>` orphans the
    child exactly like SIGKILL does, just with a signal that has no reason to.
    """
    raise SystemExit(128 + signum)


def _actual_command() -> str:
    """The invocation that produced this artifact, flags and all.

    SCENARIO_COMMAND is the documented default; recording it unconditionally
    would have every run claim to be the flagless one, so an artifact written
    under --scenario-id E2E2 would name a command that writes E2E1.json
    instead. A proof that names a different invocation is not proof of this
    one.
    """
    flags = " ".join(sys.argv[1:])
    return SCENARIO_COMMAND + (f" {flags}" if flags else "")


def _requested_output() -> tuple[pathlib.Path, str]:
    """Where to write, and under which scenario id.

    Five sealed contracts across this repository all bind
    test-output/E2E1.json, and four different commands write it - every
    task so far has called its primary scenario E2E1. That is harmless while
    each is run alone and actively harmful when they are not: in one full
    regression sweep this script overwrote the Godot detection-bridge
    scenario's artifact, and the record of why that scenario had failed was
    gone before it could be read.

    So a caller may ask for its own file. The default is untouched, because
    changing it would mean the sealed contracts' own commands no longer
    reproduce the artifacts they are bound to.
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
    signal.signal(signal.SIGTERM, _reraise_as_system_exit)
    evidence: dict = {
        "scenario_id": scenario_id,
        "kind": "integrated-e2e",
        "baseline_id": BASELINE_ID,
        "command": _actual_command(),
        "real_runtime": True,
        "mock_only": False,
        "entrypoint": "uvicorn serving app.main:app as a real subprocess on an ephemeral local port, driven over HTTP by httpx",
        "python_version": sys.version,
        "dependency_versions": {
            "opencv": cv2.__version__,
            "numpy": np.__version__,
            "fastapi": fastapi.__version__,
            "uvicorn": uvicorn.__version__,
            "httpx": httpx.__version__,
        },
        "requests": {},
        "intersection_over_union": {},
        "observed_layers": [],
    }

    port = _free_port()
    base_url = f"http://127.0.0.1:{port}"
    evidence["bound_port"] = port
    server_command = [
        sys.executable,
        "-m",
        "uvicorn",
        "app.main:app",
        "--host",
        "127.0.0.1",
        "--port",
        str(port),
        "--log-level",
        "warning",
    ]
    evidence["server_launch_command"] = " ".join(server_command)

    # Known limitation: a SIGKILL delivered to this script's own PID (not its
    # process group) reaches this process before the `finally` block below can
    # run, and no Python code can execute after that - the uvicorn child is
    # orphaned, reparented, and keeps running. Confirmed reproducible; there is
    # no userspace fix for a kill this script is never given the chance to
    # see. SIGINT and SIGTERM are both unaffected and let `finally` run,
    # verified by isolating each signal to this process's own PID and
    # confirming the uvicorn child is gone afterward - SIGINT because Python's
    # default disposition already raises KeyboardInterrupt, SIGTERM because
    # _reraise_as_system_exit installs the same behaviour for it explicitly.
    # An earlier version of this comment claimed SIGTERM was already safe
    # without that handler; it was not, and nothing had tested it in
    # isolation from SIGINT to notice.
    process = subprocess.Popen(
        server_command,
        cwd=str(SERVICE_DIR),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    try:
        wait_seconds = _wait_until_ready(base_url, time.monotonic() + READY_TIMEOUT_SECONDS)
        evidence["readiness_wait_seconds"] = round(wait_seconds, 3)
        became_ready = wait_seconds < READY_TIMEOUT_SECONDS and process.poll() is None
        _check(
            "server_becomes_ready",
            became_ready,
            f"ready after {wait_seconds:.2f}s (process alive: {process.poll() is None})",
        )
        if became_ready:
            evidence["observed_layers"].append("entrypoint")
            _run(base_url, "127.0.0.1", port, evidence)
        else:
            output = process.stdout.read() if process.stdout else ""
            evidence["startup_output"] = output[-4000:]
    finally:
        # uvicorn does not catch SIGTERM and exit(0); it dies BY the signal, so
        # a graceful stop leaves returncode == -SIGTERM (POSIX convention), not
        # 0. Checking only "wait() did not time out" cannot tell that apart
        # from a crash: a handler that called os._exit(17) still returns
        # promptly and was reported as clean by an earlier version of this
        # check. Escalating to kill() is the one case genuinely not clean.
        process.terminate()
        try:
            process.wait(timeout=SHUTDOWN_TIMEOUT_SECONDS)
            shutdown_clean = process.returncode == -signal.SIGTERM
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=SHUTDOWN_TIMEOUT_SECONDS)
            shutdown_clean = False
        evidence["shutdown"] = {
            "terminated_cleanly": shutdown_clean,
            "returncode": process.returncode,
        }
        _check(
            "process_shuts_down_cleanly",
            shutdown_clean,
            f"returncode {process.returncode} after terminate() (expected -{int(signal.SIGTERM)} "
            f"for a genuine SIGTERM exit) within {SHUTDOWN_TIMEOUT_SECONDS}s",
        )
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.settimeout(1.0)
            port_released = probe.connect_ex(("127.0.0.1", port)) != 0
        _check("port_is_released", port_released, f"port {port} refuses new connections after shutdown")

    evidence["checks"] = _checks
    evidence["failures"] = _failures
    evidence["result"] = "PASS" if not _failures else "FAIL"
    evidence["exit_code"] = 0 if not _failures else 1

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(evidence, indent=2))
    print(f"wrote {output_path}")

    for failure in _failures:
        print(f"FAIL: {failure}", file=sys.stderr)
    print(f"{scenario_id}_RESULT={evidence['result']} checks={_checks} failures={len(_failures)}")
    return 0 if not _failures else 1


if __name__ == "__main__":
    sys.exit(main())
