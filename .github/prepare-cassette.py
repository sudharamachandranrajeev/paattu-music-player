"""Prepare an isolated, unsigned-by-production, emulator-only checkout."""
from pathlib import Path
import shutil
import sys

repo = Path(__file__).resolve().parents[1]
root = Path(sys.argv[1]).resolve()
if root == repo or repo in root.parents or root.exists():
    raise SystemExit("Expected a new scratch directory outside the checkout")
app = root / "app"
shutil.copytree(repo / "app", app, ignore=shutil.ignore_patterns("build", ".dart_tool", ".gradle", "local.properties"))
native = app / "android/app/src/main/kotlin/dev/paattu/paattu"
shutil.copyfile(repo / ".github/FixtureVideo.kt", native / "FixtureVideo.kt")


def replace(path, old, new):
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        raise SystemExit(f"Fixture seam changed in {path.name}")
    path.write_text(text.replace(old, new), encoding="utf-8")


# Start the actual offline audio player without depending on UI coordinates.
replace(app / "lib/main.dart", "  fire(listenBrainz.sync());\n  fire(brahma.start());",
        """  await player.playTrack(library.track('fixture-silence')!);
  print('Fixture audio started');
  fire(brahma.start());""")
# Use an inert placeholder, never sent to the network. Keep the real demand
# channel, source validation, media ID, texture, blur and playback checks.
replace(app / "lib/src/cassette_picture.dart", "return (await sources.videoFor(track, active: active))?.picture;",
        "return ResolvedStream(Uri.https('fixture.googlevideo.com', '/silent'), codec: 'h264');")
replace(native / "CassetteVideo.kt", '''p.setDataSource(context, android.net.Uri.parse(source.url),
                        source.headers + ("android-allow-cross-domain-redirect" to "0"))''',
        '''check(source.url == "https://fixture.googlevideo.com/silent")
                    val clip = java.io.File(context.filesDir, "motion.mp4")
                    p.setDataSource(clip.path)''')
replace(native / "CassetteVideo.kt", "private var firstFrame = true",
        "private var frames = 0\n            private var firstFrame = true")
replace(native / "CassetteVideo.kt", "if (firstFrame && prepared && current === source) {",
        '''if (prepared && current === source && layer.isShown && ++frames == 5) {
                    android.util.Log.i("CassetteProof", "Five frames on visible blurred texture")
                }
                if (firstFrame && prepared && current === source) {''')
replace(native / "CassetteVideo.kt", "layer.setRenderEffect(RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP))",
        '''layer.setRenderEffect(RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP))
                android.util.Log.i("CassetteProof", "Applied blur radius $radius")''')
replace(native / "MainActivity.kt", "super.configureFlutterEngine(flutterEngine)",
        '''super.configureFlutterEngine(flutterEngine)
        val fixture = java.io.File(filesDir, "motion.mp4")
        Thread {
            makeFixture(fixture)
            android.util.Log.i("CassetteProof", "Video ready")
        }.start()''')
replace(native / "CassetteBridge.kt", "registered = true",
        'registered = true\n                android.util.Log.i("CassetteProof", "Wake receiver armed")')
