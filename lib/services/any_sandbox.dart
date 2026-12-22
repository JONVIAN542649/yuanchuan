import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'any_harness.dart';
import 'any_security.dart';

class SandboxRunResult {
  const SandboxRunResult({
    required this.backend,
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.timedOut = false,
  });

  final String backend; // 'docker' | 'job_object' | 'restricted_process'
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;

  String formatOutput() {
    final buf = StringBuffer('[$backend] 退出码 $exitCode');
    if (timedOut) buf.write('（已超时终止）');
    if (stdout.trim().isNotEmpty) {
      buf.write('\n${stdout.trim()}');
    }
    if (stderr.trim().isNotEmpty) {
      buf.write('\n[stderr]\n${stderr.trim()}');
    }
    final text = buf.toString();
    return text.length > 16000 ? '${text.substring(0, 16000)}\n…（已截断）' : text;
  }
}

/// Bug 3 [7] 独立代码沙箱：
/// - 优先 Docker 容器（无网、限 CPU/内存/PID、只读根文件系统、仅挂载工作区）；
/// - 无 Docker 时自动降级 Windows Job Object 受限子进程（退出即连带清理整棵进程树、内存/进程数限额）；
/// - 始终使用最小白名单环境变量并对输出执行密钥脱敏。
class AnyCodeSandbox {
  AnyCodeSandbox._();

  static DateTime? _dockerCheckedAt;
  static bool _dockerAvailable = false;

  static Future<bool> isDockerAvailable({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _dockerCheckedAt != null &&
        DateTime.now().difference(_dockerCheckedAt!) <
            const Duration(minutes: 1)) {
      return _dockerAvailable;
    }
    try {
      final proc = await Process.start(
        'docker',
        const ['info', '--format', '{{.ServerVersion}}'],
        includeParentEnvironment: false,
        environment: AnySecurity.sanitizeChildEnvironment(Platform.environment),
      );
      unawaited(proc.stdout.drain<void>());
      unawaited(proc.stderr.drain<void>());
      final code = await proc.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );
      _dockerAvailable = code == 0;
    } catch (_) {
      _dockerAvailable = false;
    }
    _dockerCheckedAt = DateTime.now();
    return _dockerAvailable;
  }

  static Future<SandboxRunResult> run({
    required String language,
    required String code,
    required String workspaceDir,
    int timeoutSec = 20,
    int memoryMb = 512,
    AnyCancellation? cancellation,
    Iterable<String> secrets = const [],
    bool? useDockerOverride,
  }) async {
    cancellation?.check();
    final lang = language.trim().toLowerCase();
    final safeTimeout = timeoutSec.clamp(2, 120);
    final safeMemory = memoryMb.clamp(64, 2048);
    await Directory(workspaceDir).create(recursive: true);

    final useDocker = useDockerOverride ?? await isDockerAvailable();
    if (useDocker) {
      return _runDocker(
        lang: lang,
        code: code,
        workspaceDir: workspaceDir,
        timeoutSec: safeTimeout,
        memoryMb: safeMemory,
        cancellation: cancellation,
        secrets: secrets,
      );
    }
    return _runRestrictedLocal(
      lang: lang,
      code: code,
      workspaceDir: workspaceDir,
      timeoutSec: safeTimeout,
      memoryMb: safeMemory,
      cancellation: cancellation,
      secrets: secrets,
    );
  }

  static Future<SandboxRunResult> _runDocker({
    required String lang,
    required String code,
    required String workspaceDir,
    required int timeoutSec,
    required int memoryMb,
    AnyCancellation? cancellation,
    Iterable<String> secrets = const [],
  }) async {
    final containerName = 'yc-sb-${DateTime.now().microsecondsSinceEpoch}';
    final (image, cmd) = switch (lang) {
      'python' || 'py' => ('python:3.11-alpine', ['python3', '-c', code]),
      'javascript' || 'js' || 'node' => ('node:20-alpine', ['node', '-e', code]),
      'sh' || 'bash' || 'shell' => ('alpine:3.20', ['sh', '-c', code]),
      _ => throw FormatException('Docker 沙箱暂不支持语言：$lang'),
    };
    final args = [
      'run',
      '--rm',
      '--name',
      containerName,
      '--network=none',
      '--cpus=1',
      '--memory=${memoryMb}m',
      '--pids-limit=128',
      '--read-only',
      '--tmpfs',
      '/tmp:rw,noexec,nosuid,size=64m',
      '-v',
      '${p.normalize(workspaceDir)}:/workspace:rw',
      '-w',
      '/workspace',
      image,
      ...cmd,
    ];
    final proc = await Process.start(
      'docker',
      args,
      workingDirectory: workspaceDir,
      includeParentEnvironment: false,
      environment: AnySecurity.sanitizeChildEnvironment(Platform.environment),
    );
    cancellation?.command = proc;
    final outFuture =
        proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final errFuture =
        proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    var timedOut = false;
    final codeOut = await proc.exitCode.timeout(
      Duration(seconds: timeoutSec),
      onTimeout: () {
        timedOut = true;
        unawaited(Process.run('docker', ['kill', containerName]).catchError(
            (_) => ProcessResult(0, 1, '', '')));
        proc.kill();
        return -1;
      },
    );
    cancellation?.command = null;
    final stdoutText = AnySecurity.redactSecrets(
      await outFuture,
      knownSecrets: secrets,
    );
    final stderrText = AnySecurity.redactSecrets(
      await errFuture,
      knownSecrets: secrets,
    );
    return SandboxRunResult(
      backend: 'docker',
      exitCode: codeOut,
      stdout: stdoutText,
      stderr: stderrText,
      timedOut: timedOut,
    );
  }

  static Future<SandboxRunResult> _runRestrictedLocal({
    required String lang,
    required String code,
    required String workspaceDir,
    required int timeoutSec,
    required int memoryMb,
    AnyCancellation? cancellation,
    Iterable<String> secrets = const [],
  }) async {
    final (exe, args) = switch (lang) {
      'python' || 'py' => ('python', ['-c', code]),
      'javascript' || 'js' || 'node' => ('node', ['-e', code]),
      'powershell' || 'ps1' || 'ps' => (
          Platform.isWindows ? 'powershell.exe' : 'pwsh',
          ['-NoProfile', '-NonInteractive', '-Command', code]
        ),
      'sh' || 'bash' || 'shell' => ('sh', ['-c', code]),
      'cmd' when Platform.isWindows => ('cmd.exe', ['/c', code]),
      _ => throw FormatException('不支持的沙箱语言：$lang'),
    };
    final proc = await Process.start(
      exe,
      args,
      workingDirectory: workspaceDir,
      includeParentEnvironment: false,
      environment: AnySecurity.sanitizeChildEnvironment(Platform.environment),
    );
    final job = Platform.isWindows
        ? _WindowsJobObject.attach(proc.pid, memoryMb: memoryMb)
        : null;
    cancellation?.command = proc;
    if (cancellation?.stopped == true) {
      job?.terminate();
      proc.kill();
    }
    await proc.stdin.close();
    final outFuture =
        proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final errFuture =
        proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    var timedOut = false;
    final exitCode = await proc.exitCode.timeout(
      Duration(seconds: timeoutSec),
      onTimeout: () {
        timedOut = true;
        job?.terminate();
        proc.kill();
        return -1;
      },
    );
    cancellation?.command = null;
    job?.close();
    final stdoutText = AnySecurity.redactSecrets(
      await outFuture,
      knownSecrets: secrets,
    );
    final stderrText = AnySecurity.redactSecrets(
      await errFuture,
      knownSecrets: secrets,
    );
    return SandboxRunResult(
      backend: job != null ? 'job_object' : 'restricted_process',
      exitCode: exitCode,
      stdout: stdoutText,
      stderr: stderrText,
      timedOut: timedOut,
    );
  }
}

// ───── Windows Job Object FFI 受限进程包装 ─────
const int _jobObjectExtendedLimitInformation = 9;
const int _jobLimitActiveProcess = 0x00000008;
const int _jobLimitProcessMemory = 0x00000100;
const int _jobLimitKillOnJobClose = 0x00002000;
const int _processSetQuotaAndTerminate = 0x0001 | 0x0100;

final class _IoCounters extends Struct {
  @Uint64()
  external int readOperationCount;
  @Uint64()
  external int writeOperationCount;
  @Uint64()
  external int otherOperationCount;
  @Uint64()
  external int readTransferCount;
  @Uint64()
  external int writeTransferCount;
  @Uint64()
  external int otherTransferCount;
}

final class _JobObjectBasicLimitInformation extends Struct {
  @Int64()
  external int perProcessUserTimeLimit;
  @Int64()
  external int perJobUserTimeLimit;
  @Uint32()
  external int limitFlags;
  @IntPtr()
  external int minimumWorkingSetSize;
  @IntPtr()
  external int maximumWorkingSetSize;
  @Uint32()
  external int activeProcessLimit;
  @IntPtr()
  external int affinity;
  @Uint32()
  external int priorityClass;
  @Uint32()
  external int schedulingClass;
}

final class _JobObjectExtendedLimitInformation extends Struct {
  external _JobObjectBasicLimitInformation basicLimitInformation;
  external _IoCounters ioInfo;
  @IntPtr()
  external int processMemoryLimit;
  @IntPtr()
  external int jobMemoryLimit;
  @IntPtr()
  external int peakProcessMemoryUsed;
  @IntPtr()
  external int peakJobMemoryUsed;
}

typedef _CreateJobObjectWNative = IntPtr Function(
    Pointer<Void> lpJobAttributes, Pointer<Utf16> lpName);
typedef _CreateJobObjectWDart = int Function(
    Pointer<Void> lpJobAttributes, Pointer<Utf16> lpName);
typedef _SetInformationJobObjectNative = Int32 Function(
    IntPtr hJob, Int32 infoClass, Pointer<Void> info, Uint32 infoLength);
typedef _SetInformationJobObjectDart = int Function(
    int hJob, int infoClass, Pointer<Void> info, int infoLength);
typedef _OpenProcessNative = IntPtr Function(
    Uint32 desiredAccess, Int32 inheritHandle, Uint32 processId);
typedef _OpenProcessDart = int Function(
    int desiredAccess, int inheritHandle, int processId);
typedef _AssignProcessToJobObjectNative = Int32 Function(
    IntPtr hJob, IntPtr hProcess);
typedef _AssignProcessToJobObjectDart = int Function(int hJob, int hProcess);
typedef _TerminateJobObjectNative = Int32 Function(
    IntPtr hJob, Uint32 exitCode);
typedef _TerminateJobObjectDart = int Function(int hJob, int exitCode);
typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

class _WindowsJobObject {
  _WindowsJobObject._(this._handle);

  final int _handle;
  bool _closed = false;

  static final _k32 = DynamicLibrary.open('kernel32.dll');
  static final _createJobObject = _k32
      .lookupFunction<_CreateJobObjectWNative, _CreateJobObjectWDart>(
          'CreateJobObjectW');
  static final _setInfo = _k32.lookupFunction<_SetInformationJobObjectNative,
      _SetInformationJobObjectDart>('SetInformationJobObject');
  static final _openProcess = _k32
      .lookupFunction<_OpenProcessNative, _OpenProcessDart>('OpenProcess');
  static final _assignProcess = _k32.lookupFunction<
      _AssignProcessToJobObjectNative,
      _AssignProcessToJobObjectDart>('AssignProcessToJobObject');
  static final _terminateJob =
      _k32.lookupFunction<_TerminateJobObjectNative, _TerminateJobObjectDart>(
          'TerminateJobObject');
  static final _closeHandle = _k32
      .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');

  static _WindowsJobObject? attach(int pid, {required int memoryMb}) {
    final job = _createJobObject(nullptr, nullptr);
    if (job == 0) return null;
    final info = calloc<_JobObjectExtendedLimitInformation>();
    try {
      info.ref.basicLimitInformation.limitFlags = _jobLimitKillOnJobClose |
          _jobLimitProcessMemory |
          _jobLimitActiveProcess;
      info.ref.basicLimitInformation.activeProcessLimit = 16;
      info.ref.processMemoryLimit = memoryMb * 1024 * 1024;
      final configured = _setInfo(
        job,
        _jobObjectExtendedLimitInformation,
        info.cast<Void>(),
        sizeOf<_JobObjectExtendedLimitInformation>(),
      );
      if (configured == 0) {
        _closeHandle(job);
        return null;
      }
    } finally {
      calloc.free(info);
    }
    final hProc = _openProcess(_processSetQuotaAndTerminate, 0, pid);
    if (hProc == 0) {
      _closeHandle(job);
      return null;
    }
    final assigned = _assignProcess(job, hProc);
    _closeHandle(hProc);
    if (assigned == 0) {
      _closeHandle(job);
      return null;
    }
    return _WindowsJobObject._(job);
  }

  void terminate() {
    if (_closed) return;
    _terminateJob(_handle, 1);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _closeHandle(_handle);
  }
}
