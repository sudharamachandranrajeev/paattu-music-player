# Paattu release policy

Treat every request to release Paattu as a coordinated release of **all supported platforms** unless the user explicitly limits that release. Include any future supported targets. Today this means Windows x64 setup and portable ZIP, Linux x64 AppImage and tarball, Android phone APK and Android TV APK. Even a change specific to one platform keeps every supported platform on the same release.

- Keep version declarations in sync and advance the Android build number. Check the last official installer on each platform, even when the previous versions differ.
- Follow all workspace release and security requirements. Require independent review, local tests, analysis, security scans of the staged files, full diff and outgoing history, and green CI on the exact commit before tagging.
- Use the full release workflow without a platform restriction. Keep Windows and Android in-place upgrade tests current. Verify playlists, preferences and listening history with sample data, Android signing continuity and offline data, and Linux startup for both packages. Do not publish a partial release when a required job fails.
- Verify every required job and artifact, checksums, signatures where applicable and updater visibility. Report verified downloads and any untested devices explicitly. Do not move a published tag or tell users to uninstall or clear storage to update.
