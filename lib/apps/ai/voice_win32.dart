import 'dart:async';
import 'dart:io';

/// Lightweight Windows microphone recorder built over Windows Multimedia (`winmm.dll` MCI)
/// via a transient PowerShell host, requiring zero external native plugins.
class WinVoiceRecorder {
  Process? _proc;
  String? _path;
  DateTime? _startedAt;
  final _ready = Completer<void>();

  Future<bool> start() async {
    await cancel();
    if (!Platform.isWindows) return false;
    final dir = await Directory.systemTemp.createTemp('ember_voice_');
    final path = '${dir.path}\\note.wav';
    _path = path;
    _startedAt = DateTime.now();

    const script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class WinMci {
  [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
  public static extern int mciSendString(string cmd, StringBuilder ret, int len, IntPtr cb);
  public static void Run(string cmd) {
    int err = mciSendString(cmd, null, 0, IntPtr.Zero);
    if (err != 0) throw new Exception("MCI error " + err + " on: " + cmd);
  }
}
"@
$outPath = $env:EMBER_VOICE_OUT
[WinMci]::Run("open new Type waveaudio Alias embrec")
try {
  [WinMci]::Run("set embrec samplespersec 16000 channels 1 bitspersample 16 alignment 2 bytespersec 32000")
} catch {}
[WinMci]::Run("record embrec")
[Console]::Out.WriteLine("READY")
[Console]::Out.Flush()
$line = [Console]::In.ReadLine()
if ($line -eq "STOP") {
  [WinMci]::Run("stop embrec")
  [WinMci]::Run("save embrec `"$outPath`"")
}
[WinMci]::Run("close embrec")
''';

    final proc = await Process.start(
      'powershell',
      ['-NoProfile', '-NonInteractive', '-Command', script],
      environment: {'EMBER_VOICE_OUT': path},
    );
    _proc = proc;
    final firstReady = Completer<bool>();
    proc.stdout.transform(SystemEncoding().decoder).listen((chunk) {
      if (chunk.contains('READY') && !firstReady.isCompleted) {
        firstReady.complete(true);
      }
    });
    proc.exitCode.then((_) {
      if (!firstReady.isCompleted) firstReady.complete(false);
    });
    return firstReady.future.timeout(const Duration(seconds: 6), onTimeout: () => false);
  }

  Future<(String, int)?> stop() async {
    final proc = _proc;
    final path = _path;
    final started = _startedAt;
    _proc = null;
    if (proc == null || path == null) return null;
    try {
      proc.stdin.writeln('STOP');
      await proc.stdin.flush();
      await proc.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
        proc.kill();
        return -1;
      });
    } catch (_) {
      proc.kill();
    }
    final f = File(path);
    if (!await f.exists() || await f.length() <= 44) return null;
    final ms = started == null ? 0 : DateTime.now().difference(started).inMilliseconds;
    return (path, ms);
  }

  Future<void> cancel() async {
    final proc = _proc;
    final path = _path;
    _proc = null;
    _path = null;
    _startedAt = null;
    if (proc != null) {
      try {
        proc.stdin.writeln('CANCEL');
        await proc.stdin.flush();
      } catch (_) {}
      proc.kill();
    }
    if (path != null) {
      try {
        final parent = File(path).parent;
        if (await parent.exists()) await parent.delete(recursive: true);
      } catch (_) {}
    }
    if (!_ready.isCompleted) _ready.complete();
  }
}
