"""Synthetic data and playback checks, only on a disposable GitHub Actions AVD."""
import datetime
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

package = "dev.paattu.paattu"
base = f"/data/user/0/{package}"
files = base + "/files"
song = {"id": "fixture-silence", "title": "Fixture Silence", "duration": 180, "site": "youtube"}
play = {"id": song["id"], "at": 1700000000, "heard": 137, "length": 180}
playlist = {"id": "paattu-trip", "title": "Fixture Trip", "local": True,
            "saved": True, "tracks": [song["id"]]}
stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def adb(*args, binary=False):
    result = subprocess.run(["adb", *args], stdout=subprocess.PIPE, check=True, timeout=40)
    return result.stdout if binary else result.stdout.decode().strip()


def shell(*args):
    return adb("shell", *args)


def require(ok, message):
    if not ok:
        raise SystemExit(message)
    print(message, "OK", flush=True)


def audio():
    data = io.BytesIO()
    with wave.open(data, "wb") as wav:
        wav.setparams((1, 2, 8000, 0, "NONE", ""))
        wav.writeframes(bytes(180 * 8000 * 2))
    return data.getvalue()


def documents():
    entry = {"file": "silence.wav", "bytes": len(audio()), "codec": "wav", "plays": 0,
             "saved": stamp, "used": stamp, "track": song}
    return {
        "library.json": {"version": 1, "mixesVersion": 2, "users": {}, "removed": {}, "mixes": [],
                         "playlists": {playlist["id"]: playlist}, "tracks": {song["id"]: song}},
        "settings.json": {"batteryAsked": True, "autoRadio": False, "discoverHome": False,
                          "theme": "porcelain", "updateChecked": stamp, "balanceVolume": False},
        "history.json": {"version": 1, "plays": [play], "removed": [], "tracks": {song["id"]: song},
                         "made": {"daily": {"key": "2023-11-14", "tracks": [song["id"]]}}},
        "offline/paattu-offline.json": {"songs": {"youtube:fixture-silence": entry}},
    }


def verify():
    for name, expected in documents().items():
        actual = json.loads(adb("exec-out", "cat", files + "/" + name))
        if name == "settings.json":
            valid = all(actual.get(k) == v for k, v in expected.items() if k != "updateChecked")
        elif name == "library.json":
            valid = (actual["playlists"][playlist["id"]]["tracks"] == playlist["tracks"]
                     and actual["tracks"][song["id"]]["title"] == song["title"])
        elif name == "history.json":
            valid = play in actual["plays"]
        else:
            valid = actual["songs"]["youtube:fixture-silence"]["file"] == "silence.wav"
        require(valid, f"Preserved {name}")
    require(adb("exec-out", "cat", files + "/offline/silence.wav", binary=True) == audio(),
            "Preserved every offline audio byte")


def fixture(mode):
    adb("root")
    adb("wait-for-device")
    try:
        require(shell("id", "-u") == "0", "Disposable userdebug AVD")
        uid = shell("stat", "-c", "%u", base)
        require(uid.isdigit() and int(uid) >= 10000, "Isolated app UID")
        if mode == "seed":
            with tempfile.TemporaryDirectory() as temp:
                folder = Path(temp)
                (folder / "offline").mkdir()
                for name, value in documents().items():
                    (folder / name).write_text(json.dumps(value), encoding="utf-8")
                (folder / "offline/silence.wav").write_bytes(audio())
                shell("mkdir", "-p", files + "/offline")
                for name in [*documents(), "offline/silence.wav"]:
                    require(shell("if [ -e " + files + "/" + name + " ]; then echo exists; fi") == "",
                            "Empty fixture destination")
                    adb("push", str(folder / name), files + "/" + name)
                shell("chown", "-R", uid + ":" + uid, files)
                shell("restorecon", "-RF", files)
                Path("smoke/fixture-uid").write_text(uid)
        else:
            require(uid == Path("smoke/fixture-uid").read_text(), "Android retained the same UID")
        verify()
    finally:
        adb("unroot")
        adb("wait-for-device")


def await_event(label, ready, seconds=45):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if ready():
            print(label, "OK", flush=True)
            return
    print(adb("logcat", "-d", "-s", "CassetteProof:I", "AndroidRuntime:E", "flutter:E")[-3000:])
    raise SystemExit("Timed out waiting for " + label)


def cassette():
    shell("pm", "grant", package, "android.permission.POST_NOTIFICATIONS")
    shell("appops", "set", package, "android:system_alert_window", "allow")
    shell("locksettings", "set-disabled", "false")
    shell("settings", "put", "global", "animator_duration_scale", "1")
    adb("logcat", "-c")
    shell("am", "start", "-W", "-n", package + "/.MainActivity")

    def proof():
        return adb("logcat", "-d", "-s", "CassetteProof:I")

    def resumed():
        return " ".join(line for line in shell("dumpsys", "activity", "activities").splitlines()
                        if "resumedactivity" in line.lower())

    await_event("Playing session and synthetic video",
                lambda: "Wake receiver armed" in proof() and "Video ready" in proof(), 90)
    shell("input", "keyevent", "KEYCODE_HOME")
    await_event("Paattu is backgrounded", lambda: bool(resumed()) and package not in resumed())
    shell("input", "keyevent", "KEYCODE_SLEEP")
    await_event("Display asleep", lambda: "mWakefulness=Asleep" in shell("dumpsys", "power"))
    await_event("Keyguard showing", lambda: "mKeyguardShowing=true" in shell("dumpsys", "window", "policy")
                or "showing=true" in shell("dumpsys", "window", "policy"))
    require("Five frames" not in proof(), "No visible decoder before wake")
    shell("input", "keyevent", "KEYCODE_WAKEUP")
    await_event("Automatic cassette resumed", lambda: "LockPlayerActivity" in resumed())
    await_event("Rendered moving frames", lambda: "Five frames on visible blurred texture" in proof())
    require("Applied blur radius" in proof(), "Blur applied")
    require("LockPlayerActivity" in resumed(), "Cassette still in foreground")
    print(proof())
    Path("smoke/cassette.png").write_bytes(adb("exec-out", "screencap", "-p", binary=True))


if __name__ == "__main__":
    require(os.environ.get("GITHUB_ACTIONS") == "true" and adb("get-serialno").startswith("emulator-")
            and shell("getprop", "ro.kernel.qemu") == "1", "GitHub Actions emulator only")
    Path("smoke").mkdir(exist_ok=True)
    mode = sys.argv[1]
    if mode in ("seed", "verify"):
        fixture(mode)
    elif mode == "cassette":
        cassette()
    else:
        raise SystemExit("Unknown fixture mode")
