#!/usr/bin/env python3
"""Run the same offline-resume scenario in the iPhone, Mac and Apple TV test hosts."""
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
from contextlib import ExitStack, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit
from uuid import UUID, uuid4

ROOT = Path(__file__).resolve().parents[1]
MEDIA = ROOT / "App" / "PhoneTests" / "Fixtures"
TITLE = "Holiday Resume"
RUNTIME = 20 * 10_000_000


class ResumeServer(ThreadingHTTPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), ResumeHandler)
        self.run_id = uuid4().hex
        self.item = f"holiday-{self.run_id}"
        self.position = None
        self.reads = {}
        self.lock = Lock()
        self.devices = {f"Bearer {self.run_id}-{device}": device for device in ("iphone", "mac", "tvos")}
        self.assets = {
            "/media/master.m3u8": (
                "application/vnd.apple.mpegurl",
                b'#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=120000,RESOLUTION=160x90,CODECS="avc1.42c01e,mp4a.40.2"\n'
                b"HolidayCancellation.m3u8\n",
            )
        }
        for name in ["HolidayCancellation.m3u8", "HolidayCancellationInit.mp4",
                     *(f"HolidayCancellation0{index}.m4s" for index in range(5))]:
            kind = "application/vnd.apple.mpegurl" if name.endswith(".m3u8") else "video/mp4"
            self.assets[f"/media/{name}"] = (kind, (MEDIA / name).read_bytes())

    @property
    def address(self):
        return f"http://127.0.0.1:{self.server_port}"


class ResumeHandler(BaseHTTPRequestHandler):
    server: ResumeServer

    def log_message(self, *_):
        # The runner prints one verdict per platform. The HTTP requests are
        # test data and include separate per-device tokens.
        pass

    def reply(self, status, content_type, body):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def json_reply(self, value, status=200):
        self.reply(status, "application/json", json.dumps(value).encode())

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = urlsplit(self.path).path
        if path in self.server.assets:
            content_type, body = self.server.assets[path]
            self.reply(200, content_type, body)
            return
        device = self.server.devices.get(self.headers.get("Authorization"))
        if device is None:
            self.json_reply({}, 401)
            return
        item = {"id": self.server.item, "name": TITLE, "type": "Movie"}
        if path == "/api/v1/auth/session":
            self.json_reply({"authenticated": True, "user": {
                "id": self.server.run_id, "name": "Offline Resume Viewer", "isAdmin": False,
            }})
        elif path == "/api/v1/library":
            self.json_reply({"state": "ok", "items": [item]})
        elif path == "/api/v1/library/resume":
            with self.server.lock:
                position = self.server.position
                self.server.reads[device] = position
            items = [] if position is None else [{
                "id": self.server.item, "kind": "movie", "title": TITLE, "positionTicks": position,
                "runtimeTicks": RUNTIME, "playedPercentage": position * 100 / RUNTIME, "upNext": False,
            }]
            self.json_reply({"state": "ok", "items": items})
        elif path == f"/api/v1/playback/items/{self.server.item}":
            self.json_reply({"state": "ok", "item": {
                **item, "streamUrl": "/media/master.m3u8", "playbackMethod": "hls",
                "quality": "medium", "runtimeTicks": RUNTIME, "subtitles": [],
            }})
        elif path in {"/api/v1/library/requested", "/api/v1/activity"}:
            self.json_reply({"items": []})
        else:
            self.json_reply({}, 404)

    def do_POST(self):
        url = urlsplit(self.path)
        if (url.path != f"/api/v1/playback/items/{self.server.item}/stop"
                or self.server.devices.get(self.headers.get("Authorization")) != "iphone"):
            self.json_reply({}, 404)
            return
        # Older clients omit the optional viewing ID. Validate it when sent.
        if url.query:
            try:
                viewing, = parse_qs(url.query, keep_blank_values=True).get("viewing", [])
                if str(UUID(viewing)) != viewing.lower():
                    raise ValueError
            except ValueError:
                self.json_reply({}, 400)
                return
        position = json.loads(self.rfile.read(int(self.headers["Content-Length"]))).get("positionTicks")
        if type(position) is not int or not 0 < position < RUNTIME:
            self.json_reply({}, 400)
            return
        with self.server.lock:
            self.server.position = position
        self.reply(204, "application/json", b"")


@contextmanager
def resume_server():
    with ResumeServer() as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            thread.join()


def invoke(*command, capture=False):
    result = subprocess.run(command, cwd=ROOT, check=True, text=True, stdout=subprocess.PIPE if capture else None)
    return result.stdout if capture else None


@contextmanager
def simulator(platform, kind):
    runtimes = json.loads(invoke("xcrun", "simctl", "list", "runtimes", "--json", capture=True))["runtimes"]
    # A runtime can be available yet support only one specific device model.
    available = [
        runtime for runtime in runtimes
        if runtime["platform"] == platform and runtime["isAvailable"]
        and any(device["identifier"] == kind for device in runtime.get("supportedDeviceTypes", []))
    ]
    if not available:
        raise RuntimeError(f"Install a {platform} simulator runtime that supports {kind}.")
    runtime = max(available, key=lambda r: tuple(map(int, r["version"].split("."))))
    name = f"Churn Resume {platform} {uuid4().hex[:8]}"
    device = invoke("xcrun", "simctl", "create", name, kind, runtime["identifier"], capture=True).strip()
    try:
        yield f"platform={platform} Simulator,id={device}"
    finally:
        test_failed = sys.exc_info()[0] is not None
        # Tests can leave the simulator booted. Shutdown also reports an
        # error when it is already off, so always try deletion afterwards.
        subprocess.run(["xcrun", "simctl", "shutdown", device], cwd=ROOT, check=False, capture_output=True)
        try:
            invoke("xcrun", "simctl", "delete", device)
        except subprocess.CalledProcessError:
            if not test_failed:
                raise
            print(f"Could not delete test simulator {device}.", file=sys.stderr)


def run_platform(directory, scheme, target, destination, server):
    print(f"== {target} against the shared resume fixture", flush=True)
    derived = directory / scheme
    result_bundle = directory / f"{scheme}.xcresult"
    only = f"-only-testing:{target}/CrossDeviceResumeTests"
    xcodebuild = ["xcodebuild"]
    if slot := shutil.which("build-slot"):
        xcodebuild.insert(0, slot)

    invoke(*xcodebuild, "build-for-testing", "-project", "App/Churn.xcodeproj", "-scheme", scheme,
           "-destination", destination, "-derivedDataPath", str(derived), only, "-quiet")
    run_files = list((derived / "Build" / "Products").glob("*.xctestrun"))
    if len(run_files) != 1:
        raise RuntimeError(f"Expected one test run specification for {target}, found {run_files}")
    run_file = run_files[0]
    config = plistlib.loads(run_file.read_bytes())
    if "TestConfigurations" in config:
        targets = [test for plan in config["TestConfigurations"] for test in plan["TestTargets"]
                   if test.get("BlueprintName") == target]
    else:
        targets = [config[target]] if target in config else []
    if not targets:
        raise RuntimeError(f"{target} is missing from {run_file.name}")
    for test in targets:
        test.setdefault("EnvironmentVariables", {}).update({
            "CHURN_RESUME_TEST_URL": server.address,
            "CHURN_RESUME_TEST_RUN": server.run_id,
        })
    run_file.write_bytes(plistlib.dumps(config))

    report = ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result_bundle)]
    try:
        invoke(*xcodebuild, "test-without-building", "-xctestrun", str(run_file), "-destination", destination,
               "-parallel-testing-enabled", "YES", only, "-resultBundlePath", str(result_bundle), "-quiet")
    except subprocess.CalledProcessError:
        if result_bundle.is_dir():
            subprocess.run(report, cwd=ROOT, check=False)
        raise
    summary = json.loads(invoke(*report, capture=True))
    if summary["passedTests"] != 1 or summary["failedTests"] != 0:
        raise RuntimeError(f"The {target} regression did not run successfully: {summary}")
    print(f"== {target} passed", flush=True)


def main():
    with ExitStack() as stack:
        directory = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="churn-cross-device-resume-")))
        server = stack.enter_context(resume_server())
        phone = stack.enter_context(simulator("iOS", "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"))
        tv = stack.enter_context(simulator("tvOS", "com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K"))
        subprocess.run(["xcodegen", "generate", "-q"], cwd=ROOT / "App", check=True)
        run_platform(directory, "ChurnPhone", "ChurnPhoneTests", phone, server)
        run_platform(directory, "ChurnMac", "ChurnMacTests", "platform=macOS", server)
        run_platform(directory, "Churn", "ChurnTVTests", tv, server)
        with server.lock:
            if server.position is None or any(server.reads.get(device) != server.position for device in ("mac", "tvos")):
                raise RuntimeError("The Mac and Apple TV must read the exact offset reported by the iPhone.")
            print(f"iPhone, Mac and Apple TV agree on {server.position / 10_000_000:.3f}s.", flush=True)


if __name__ == "__main__":
    main()
