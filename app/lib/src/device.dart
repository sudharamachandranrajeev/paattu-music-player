// What kind of device this is (MainActivity.kt's "device" channel). A TV
// has little memory and storage to spare, so Paattu keeps less there: no
// songs kept offline unless asked, a smaller picture cache and fewer songs
// held ready ahead.

import 'dart:io';

import 'package:flutter/services.dart';

import 'log.dart';

const _channel = MethodChannel('dev.paattu.paattu/device');
const _cassette = MethodChannel('dev.paattu.paattu/cassette');

Future<bool> cassetteAccess({bool open = false}) async {
  if (!Platform.isAndroid || onTv) return false;
  try {
    return await _channel.invokeMethod<bool>(open ? 'openCassetteAccess' : 'cassetteAccess') ?? false;
  } catch (_) {
    return false;
  }
}

Future<String?> cassetteWakeStatus() async {
  if (!Platform.isAndroid || onTv) return null;
  try {
    return await _cassette.invokeMethod<String>('wakeStatus');
  } catch (_) {
    return null;
  }
}

/// Whether Paattu runs on a TV (Android TV, Google TV, a TV box).
bool onTv = false;

void listenForCassette(void Function(String?)? listener) {
  _cassette.setMethodCallHandler(listener == null ? null : (call) async {
    if (call.method == 'visibleCassette') listener(call.arguments as String?);
  });
}

/// Keep stream details inside the current process. Never print the URL or headers.
Future<void> offerCassetteVideo(Map<String, Object>? source) async {
  if (!Platform.isAndroid || onTv) return;
  try {
    await _cassette.invokeMethod<void>('cassetteVideo', source);
  } on PlatformException {
    problemLog.warn('Cassette video unavailable');
  } on MissingPluginException {
    // No native surface on this host. The cassette retains its album cover.
  }
}

Future<void> setAutomaticCassette(String theme, [String buttons = 'auto']) async {
  if (!Platform.isAndroid || onTv) return;
  try {
    await _cassette.invokeMethod<void>('autoCassette', {'theme': theme, 'buttons': buttons});
  } on PlatformException catch (error) {
    problemLog.warn('Automatic cassette: ${error.code}');
  } on MissingPluginException {
    problemLog.warn('Automatic cassette unavailable');
  }
}

/// Find out once, at the start, before the settings are read.
Future<void> detectDevice() async {
  if (!Platform.isAndroid) return;
  try {
    onTv = await _channel.invokeMethod<bool>('isTv') ?? false;
  } catch (error) {
    problemLog.warn('which device: $error');
  }
}
