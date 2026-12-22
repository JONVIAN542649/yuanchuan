import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'any_harness.dart';
import 'any_security.dart';

class VisionReadResult {
  const VisionReadResult({
    required this.mimeType,
    required this.byteLength,
    required this.summary,
    this.width,
    this.height,
    this.dataUrl,
    this.ocrText = '',
  });

  final String mimeType;
  final int byteLength;
  final int? width;
  final int? height;
  final String? dataUrl;
  final String ocrText;
  final String summary;
}

/// Bug 3 [1] 图像视觉管道：原生多模态 base64 `image_url` + file_read 图片解析 + 本地 OCR 兜底。
class AnyVision {
  AnyVision._();

  static const Set<String> imageExtensions = {
    'png',
    'jpg',
    'jpeg',
    'webp',
    'bmp',
    'gif',
  };

  static String mimeForExtension(String ext) => const {
        'png': 'image/png',
        'jpg': 'image/jpeg',
        'jpeg': 'image/jpeg',
        'webp': 'image/webp',
        'bmp': 'image/bmp',
        'gif': 'image/gif',
      }[ext.toLowerCase()] ??
      'application/octet-stream';

  /// 解析常见图片头（PNG / GIF / BMP / JPEG）获取像素宽高。
  static (int?, int?) probeDimensions(Uint8List bytes) {
    if (bytes.length >= 24 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      final bd = ByteData.sublistView(bytes);
      return (bd.getUint32(16, Endian.big), bd.getUint32(20, Endian.big));
    }
    if (bytes.length >= 10 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      final bd = ByteData.sublistView(bytes);
      return (bd.getUint16(6, Endian.little), bd.getUint16(8, Endian.little));
    }
    if (bytes.length >= 26 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      final bd = ByteData.sublistView(bytes);
      return (
        bd.getInt32(18, Endian.little).abs(),
        bd.getInt32(22, Endian.little).abs()
      );
    }
    if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      var i = 2;
      while (i + 9 < bytes.length) {
        if (bytes[i] != 0xFF) {
          i++;
          continue;
        }
        final marker = bytes[i + 1];
        if (marker >= 0xC0 && marker <= 0xC3) {
          final h = (bytes[i + 5] << 8) | bytes[i + 6];
          final w = (bytes[i + 7] << 8) | bytes[i + 8];
          return (w, h);
        }
        final len = (bytes[i + 2] << 8) | bytes[i + 3];
        if (len < 2) break;
        i += 2 + len;
      }
    }
    return (null, null);
  }

  static Future<VisionReadResult> inspectImageFile(
    String filePath, {
    AnyCancellation? cancellation,
  }) async {
    final file = File(filePath);
    final bytes = await file.readAsBytes();
    final ext = filePath.split('.').last.toLowerCase();
    final mime = mimeForExtension(ext);
    final (w, h) = probeDimensions(bytes);
    final dataUrl = bytes.length <= 2 * 1024 * 1024
        ? 'data:$mime;base64,${base64Encode(bytes)}'
        : null;
    final ocr = Platform.isWindows
        ? await _runWindowsOcr(filePath, cancellation: cancellation)
        : '';
    final buf = StringBuffer(
      '图片文件：$mime，${bytes.length} B${w != null && h != null ? '，${w}x$h' : ''}',
    );
    if (dataUrl != null) {
      buf.write('（已附带多模态视觉图像供 VLM 查看）');
    } else {
      buf.write('（超过 2MB 未内联 base64，仅返回元信息与 OCR）');
    }
    if (ocr.isNotEmpty) {
      buf.write('\n[本地 OCR 提取文字]\n$ocr');
    } else {
      buf.write('\n[本地 OCR] 未提取到文字或当前环境未启用 OCR。');
    }
    return VisionReadResult(
      mimeType: mime,
      byteLength: bytes.length,
      width: w,
      height: h,
      dataUrl: dataUrl,
      ocrText: ocr,
      summary: buf.toString(),
    );
  }

  static Future<String> _runWindowsOcr(
    String filePath, {
    AnyCancellation? cancellation,
  }) async {
    if (!Platform.isWindows) return '';
    final escaped = filePath.replaceAll("'", "''");
    final script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime] | Out-Null
[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($op, $t) { $m = $asTaskGeneric.MakeGenericMethod($t); $task = $m.Invoke($null, @($op)); $task.Wait(-1) | Out-Null; $task.Result }
$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync('__PATH__')) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -ne $engine) {
  $result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
  Write-Output $result.Text
}
'''.replaceFirst('__PATH__', escaped);
    try {
      final proc = await Process.start(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', script],
        includeParentEnvironment: false,
        environment: AnySecurity.sanitizeChildEnvironment(Platform.environment),
      );
      cancellation?.command = proc;
      final outFuture =
          proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
      unawaited(proc.stderr.drain<void>());
      final code = await proc.exitCode.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );
      cancellation?.command = null;
      if (code != 0) return '';
      return (await outFuture).trim();
    } catch (_) {
      return '';
    }
  }
}
