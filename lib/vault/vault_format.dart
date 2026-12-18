import 'dart:convert';
import 'dart:typed_data';

import 'password_policy.dart';
import 'sodium_ffi.dart';

class VaultFormatException implements Exception {
  VaultFormatException(this.message);
  final String message;

  @override
  String toString() => 'VaultFormatException: $message';
}

/// Binary big-endian writer.
class VaultByteWriter {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  int get length => _builder.length;

  void writeBytes(List<int> bytes) => _builder.add(bytes);

  void writeAscii(String s) => _builder.add(ascii.encode(s));

  void writeU8(int value) {
    if (value < 0 || value > 0xFF) {
      throw ArgumentError.value(value, 'u8');
    }
    _builder.addByte(value);
  }

  void writeU16(int value) {
    if (value < 0 || value > 0xFFFF) {
      throw ArgumentError.value(value, 'u16');
    }
    final bd = ByteData(2)..setUint16(0, value, Endian.big);
    _builder.add(bd.buffer.asUint8List());
  }

  void writeU32(int value) {
    if (value < 0 || value > 0xFFFFFFFF) {
      throw ArgumentError.value(value, 'u32');
    }
    final bd = ByteData(4)..setUint32(0, value, Endian.big);
    _builder.add(bd.buffer.asUint8List());
  }

  void writeU64(BigInt value) {
    if (value < BigInt.zero || value > VaultU64.maxValue) {
      throw ArgumentError.value(value, 'u64');
    }
    final out = Uint8List(8);
    var v = value;
    for (var i = 7; i >= 0; i--) {
      out[i] = (v & BigInt.from(0xFF)).toInt();
      v = v >> 8;
    }
    _builder.add(out);
  }

  void writeLengthPrefixed(List<int> bytes) {
    writeU32(bytes.length);
    writeBytes(bytes);
  }

  void writeLengthPrefixedUtf8(String text) {
    writeLengthPrefixed(utf8.encode(text));
  }

  Uint8List toBytes() => _builder.toBytes();
}

/// Binary big-endian reader with strict bounds & trailing-bytes enforcement.
class VaultByteReader {
  VaultByteReader(this.bytes);

  final Uint8List bytes;
  int _offset = 0;

  int get offset => _offset;
  int get remaining => bytes.length - _offset;

  void ensureRemaining(int needed) {
    if (needed < 0 || remaining < needed) {
      throw VaultFormatException(
          'Unexpected EOF: need $needed bytes, have $remaining at offset $_offset');
    }
  }

  void ensureExactEnd() {
    if (_offset != bytes.length) {
      throw VaultFormatException(
          'Trailing garbage bytes detected: $remaining extra bytes after offset $_offset');
    }
  }

  Uint8List readBytes(int count) {
    ensureRemaining(count);
    final slice = Uint8List.sublistView(bytes, _offset, _offset + count);
    _offset += count;
    return Uint8List.fromList(slice);
  }

  String readAscii(int count) {
    final slice = readBytes(count);
    try {
      return ascii.decode(slice, allowInvalid: false);
    } on FormatException catch (e) {
      throw VaultFormatException('Invalid ASCII magic bytes: ${e.message}');
    }
  }

  int readU8() {
    ensureRemaining(1);
    return bytes[_offset++];
  }

  int readU16() {
    ensureRemaining(2);
    final bd = ByteData.sublistView(bytes, _offset, _offset + 2);
    _offset += 2;
    return bd.getUint16(0, Endian.big);
  }

  int readU32() {
    ensureRemaining(4);
    final bd = ByteData.sublistView(bytes, _offset, _offset + 4);
    _offset += 4;
    return bd.getUint32(0, Endian.big);
  }

  BigInt readU64() {
    ensureRemaining(8);
    var v = BigInt.zero;
    for (var i = 0; i < 8; i++) {
      v = (v << 8) | BigInt.from(bytes[_offset + i]);
    }
    _offset += 8;
    return v;
  }
}

/// Unsigned 64-bit integer helpers for JSON decimal string serialization (RFC v2.4 H8).
class VaultU64 {
  VaultU64._();

  static final BigInt maxValue = (BigInt.one << 64) - BigInt.one;
  static final RegExp _decimalRegex = RegExp(r'^(0|[1-9]\d*)$');

  static String encode(BigInt value) {
    if (value < BigInt.zero || value > maxValue) {
      throw VaultFormatException('u64 out of range: $value');
    }
    return value.toString();
  }

  static BigInt decode(Object? raw, {String field = 'u64'}) {
    if (raw is! String) {
      throw VaultFormatException(
          'Field "$field" must be unsigned decimal string, got ${raw.runtimeType}');
    }
    if (!_decimalRegex.hasMatch(raw)) {
      throw VaultFormatException('Invalid u64 decimal string "$raw" in "$field"');
    }
    final parsed = BigInt.parse(raw);
    if (parsed < BigInt.zero || parsed > maxValue) {
      throw VaultFormatException('Field "$field" overflows u64: $raw');
    }
    return parsed;
  }
}

/// Frozen Track A constants, padding, AADs, and binary file codecs (RFC v2.4).
class VaultFormat {
  VaultFormat._();

  static const int formatVersion = 2;
  static const int argon2Version = 0x13;
  static const int minMemoryKiB = 65536; // 64 MiB
  static const int maxMemoryKiB = 524288; // 512 MiB
  static const int minIterations = 3;
  static const int maxIterations = 16;
  static const int requiredParallelism = 1;
  static const int kdfOutLen = 32;
  static const int kdfSaltLen = 16;

  static const int maxIndexCipherLen = 65536 + 16; // 64 KiB padded + 16B Tag
  static const int maxSecretCipherLen = 1048576 + 16; // 1 MiB padded + 16B Tag
  static const int maxManifestCipherLen = 16777216 + 16; // 16 MiB padded + 16B Tag

  static const int ycv1MaxFiles = 50000;
  static const int ycv1MaxPerFileBytes = 16 * 1024 * 1024;
  static const int ycv1MaxTotalBytes = 256 * 1024 * 1024;
  static const int ycv1MaxPathLen = 255;

  static final RegExp activeHeaderFileRegex =
      RegExp(r'^header\.\d+\.[0-9a-f]{32}\.bin$');
  static final RegExp ycv1PathRegex = RegExp(
      r'^(headers/header\.\d+\.[0-9a-f]{32}\.bin|manifests/manifest\.[0-9a-f]{32}\.enc|checkpoints/cp\.\d+\.[0-9a-f]{32}\.enc|entries/[0-9a-f]{32}\.[0-9a-f]{32}\.enc)$');

  /// Deterministic 1 KiB fixed-step zero-padding (RFC v2.4 §4.1).
  static Uint8List pad1KiB(Uint8List payload) {
    final rawLen = 4 + payload.length;
    final paddedLen = ((rawLen + 1023) ~/ 1024) * 1024;
    final out = Uint8List(paddedLen);
    ByteData.sublistView(out, 0, 4).setUint32(0, payload.length, Endian.big);
    out.setRange(4, 4 + payload.length, payload);
    return out;
  }

  /// Strict 1 KiB fixed-step unpadding: verifies alignment and all-zero trailing bytes.
  static Uint8List unpad1KiB(Uint8List padded) {
    if (padded.length < 1024 || padded.length % 1024 != 0) {
      throw VaultFormatException(
          'Invalid padded block length ${padded.length}: must be >= 1024 and multiple of 1024');
    }
    final realLen = ByteData.sublistView(padded, 0, 4).getUint32(0, Endian.big);
    if (realLen > padded.length - 4) {
      throw VaultFormatException(
          'Corrupt padded realLen=$realLen exceeds buffer ${padded.length - 4}');
    }
    final expectedPadded = (((4 + realLen) + 1023) ~/ 1024) * 1024;
    if (expectedPadded != padded.length) {
      throw VaultFormatException(
          'Padding length mismatch: expected $expectedPadded, got ${padded.length}');
    }
    for (var i = 4 + realLen; i < padded.length; i++) {
      if (padded[i] != 0) {
        throw VaultFormatException(
            'Non-zero trailing padding byte at offset $i');
      }
    }
    return Uint8List.fromList(Uint8List.sublistView(padded, 4, 4 + realLen));
  }

  static Uint8List buildMasterSlotAad({
    required Uint8List vaultId16,
    required int dekEpoch,
    required BigInt masterSlotRevision,
    required int argon2VersionByte,
    required int normVersionByte,
    required int mKiB,
    required int t,
    required int p,
    required int outLen,
    required int localSecretFlag,
    required Uint8List masterSalt16,
    required Uint8List vaultRootPubKey32,
  }) {
    _requireLen(vaultId16, 16, 'vaultId16');
    _requireLen(masterSalt16, 16, 'masterSalt16');
    _requireLen(vaultRootPubKey32, 32, 'vaultRootPubKey32');
    final w = VaultByteWriter()
      ..writeLengthPrefixedUtf8('yc-vault/v2/aad/slot-master')
      ..writeAscii('YCH2')
      ..writeU32(formatVersion)
      ..writeBytes(vaultId16)
      ..writeU32(dekEpoch)
      ..writeU64(masterSlotRevision)
      ..writeU8(argon2VersionByte)
      ..writeU8(normVersionByte)
      ..writeU32(mKiB)
      ..writeU32(t)
      ..writeU32(p)
      ..writeU32(outLen)
      ..writeU8(localSecretFlag)
      ..writeBytes(masterSalt16)
      ..writeBytes(vaultRootPubKey32);
    return w.toBytes();
  }

  static Uint8List buildRecoverySlotAad({
    required Uint8List vaultId16,
    required int dekEpoch,
    required BigInt recoverySlotRevision,
    required Uint8List recoverySalt16,
    required Uint8List vaultRootPubKey32,
  }) {
    _requireLen(vaultId16, 16, 'vaultId16');
    _requireLen(recoverySalt16, 16, 'recoverySalt16');
    _requireLen(vaultRootPubKey32, 32, 'vaultRootPubKey32');
    final w = VaultByteWriter()
      ..writeLengthPrefixedUtf8('yc-vault/v2/aad/slot-recovery')
      ..writeAscii('YCH2')
      ..writeU32(formatVersion)
      ..writeBytes(vaultId16)
      ..writeU32(dekEpoch)
      ..writeU64(recoverySlotRevision)
      ..writeBytes(recoverySalt16)
      ..writeBytes(vaultRootPubKey32);
    return w.toBytes();
  }

  static Uint8List buildManifestAad({
    required Uint8List vaultId16,
    required int dekEpoch,
    required BigInt headerRevision,
    required Uint8List manifestId16,
    required Uint8List writerDeviceId16,
    required BigInt writerIncarnation,
    required BigInt writerCounter,
    required int sigKind,
  }) {
    _requireLen(vaultId16, 16, 'vaultId16');
    _requireLen(manifestId16, 16, 'manifestId16');
    _requireLen(writerDeviceId16, 16, 'writerDeviceId16');
    final w = VaultByteWriter()
      ..writeLengthPrefixedUtf8('yc-vault/v2/aad/manifest')
      ..writeAscii('YCM2')
      ..writeU32(formatVersion)
      ..writeBytes(vaultId16)
      ..writeU32(dekEpoch)
      ..writeU64(headerRevision)
      ..writeBytes(manifestId16)
      ..writeBytes(writerDeviceId16)
      ..writeU64(writerIncarnation)
      ..writeU64(writerCounter)
      ..writeU8(sigKind);
    return w.toBytes();
  }

  static Uint8List buildEntryAad({
    required String blockTag,
    required Uint8List vaultId16,
    required int dekEpoch,
    required Uint8List objectId16,
  }) {
    if (blockTag != 'index' && blockTag != 'secret') {
      throw ArgumentError.value(blockTag, 'blockTag');
    }
    _requireLen(vaultId16, 16, 'vaultId16');
    _requireLen(objectId16, 16, 'objectId16');
    final w = VaultByteWriter()
      ..writeLengthPrefixedUtf8('yc-vault/v2/aad/entry')
      ..writeAscii('YCE2')
      ..writeLengthPrefixedUtf8(blockTag)
      ..writeU32(formatVersion)
      ..writeBytes(vaultId16)
      ..writeU32(dekEpoch)
      ..writeBytes(objectId16);
    return w.toBytes();
  }

  static String signatureDomainForKind(int sigKind) {
    switch (sigKind) {
      case 0x01:
        return 'yc-vault/v2/sig/manifest';
      case 0x02:
        return 'yc-vault/v2/sig/auth-change';
      case 0x03:
        return 'yc-vault/v2/sig/reanchor-root';
      case 0x04:
        return 'yc-vault/v2/sig/reanchor-pwd';
      default:
        throw VaultFormatException('Unknown sigKind: 0x${sigKind.toRadixString(16)}');
    }
  }

  static Uint8List buildManifestSignatureInput({
    required int sigKind,
    required Uint8List vaultId16,
    required int dekEpoch,
    required Uint8List manifestHash32,
  }) {
    _requireLen(vaultId16, 16, 'vaultId16');
    _requireLen(manifestHash32, 32, 'manifestHash32');
    final domain = signatureDomainForKind(sigKind);
    final w = VaultByteWriter()
      ..writeLengthPrefixedUtf8(domain)
      ..writeBytes(vaultId16)
      ..writeU32(dekEpoch)
      ..writeBytes(manifestHash32);
    return w.toBytes();
  }

  static String hexLower(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static Uint8List parseHex(String hex) {
    if (hex.length % 2 != 0) {
      throw VaultFormatException('Odd hex string length');
    }
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static void _requireLen(Uint8List b, int expected, String name) {
    if (b.length != expected) {
      throw VaultFormatException(
          '$name must be $expected bytes, got ${b.length}');
    }
  }
}

/// `YCH2` header file (strictly fixed 279 bytes, RFC v2.4 §4.2.1).
class VaultHeaderFile {
  VaultHeaderFile({
    required this.vaultId,
    required this.dekEpoch,
    required this.headerRevision,
    required this.vaultRootPubKey,
    required this.masterSlotRevision,
    this.argon2Version = VaultFormat.argon2Version,
    this.normVersion = PasswordPolicy.normVersion,
    required this.mKiB,
    required this.t,
    this.p = VaultFormat.requiredParallelism,
    this.outLen = VaultFormat.kdfOutLen,
    this.localSecretFlag = 0x00,
    required this.masterSalt,
    required this.masterNonce,
    required this.masterWrappedDek,
    required this.recoverySlotRevision,
    required this.recoverySalt,
    required this.recoveryNonce,
    required this.recoveryWrappedDek,
  });

  static const int fixedByteLength = 279;

  final Uint8List vaultId;
  final int dekEpoch;
  final BigInt headerRevision;
  final Uint8List vaultRootPubKey;
  final BigInt masterSlotRevision;
  final int argon2Version;
  final int normVersion;
  final int mKiB;
  final int t;
  final int p;
  final int outLen;
  final int localSecretFlag;
  final Uint8List masterSalt;
  final Uint8List masterNonce;
  final Uint8List masterWrappedDek;
  final BigInt recoverySlotRevision;
  final Uint8List recoverySalt;
  final Uint8List recoveryNonce;
  final Uint8List recoveryWrappedDek;

  Uint8List encode() {
    final w = VaultByteWriter()
      ..writeAscii('YCH2')
      ..writeU32(VaultFormat.formatVersion)
      ..writeBytes(vaultId)
      ..writeU32(dekEpoch)
      ..writeU64(headerRevision)
      ..writeBytes(vaultRootPubKey)
      ..writeU64(masterSlotRevision)
      ..writeU8(argon2Version)
      ..writeU8(normVersion)
      ..writeU32(mKiB)
      ..writeU32(t)
      ..writeU32(p)
      ..writeU32(outLen)
      ..writeU8(localSecretFlag)
      ..writeBytes(masterSalt)
      ..writeBytes(masterNonce)
      ..writeBytes(masterWrappedDek)
      ..writeU64(recoverySlotRevision)
      ..writeBytes(recoverySalt)
      ..writeBytes(recoveryNonce)
      ..writeBytes(recoveryWrappedDek);
    final bytes = w.toBytes();
    assert(bytes.length == fixedByteLength);
    return bytes;
  }

  static VaultHeaderFile decode(Uint8List raw) {
    if (raw.length != fixedByteLength) {
      throw VaultFormatException(
          'YCH2 must be exactly $fixedByteLength bytes, got ${raw.length}');
    }
    final r = VaultByteReader(raw);
    final magic = r.readAscii(4);
    if (magic != 'YCH2') {
      throw VaultFormatException('Invalid YCH2 magic: $magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCH2 formatVersion: $ver');
    }
    final vaultId = r.readBytes(16);
    final dekEpoch = r.readU32();
    if (dekEpoch < 1) {
      throw VaultFormatException('Invalid dekEpoch: $dekEpoch');
    }
    final headerRevision = r.readU64();
    if (headerRevision < BigInt.one) {
      throw VaultFormatException('Invalid headerRevision: $headerRevision');
    }
    final vaultRootPubKey = r.readBytes(32);
    final masterSlotRevision = r.readU64();
    final argon2Ver = r.readU8();
    if (argon2Ver != VaultFormat.argon2Version) {
      throw VaultFormatException('Unsupported argon2Version: $argon2Ver');
    }
    final normVer = r.readU8();
    if (normVer != PasswordPolicy.normVersion) {
      throw VaultFormatException('Unsupported normVersion: $normVer');
    }
    final mKiB = r.readU32();
    if (mKiB < VaultFormat.minMemoryKiB || mKiB > VaultFormat.maxMemoryKiB) {
      throw VaultFormatException(
          'Argon2id mKiB=$mKiB outside [${VaultFormat.minMemoryKiB}, ${VaultFormat.maxMemoryKiB}]');
    }
    final t = r.readU32();
    if (t < VaultFormat.minIterations || t > VaultFormat.maxIterations) {
      throw VaultFormatException(
          'Argon2id t=$t outside [${VaultFormat.minIterations}, ${VaultFormat.maxIterations}]');
    }
    final p = r.readU32();
    if (p != VaultFormat.requiredParallelism) {
      throw VaultFormatException('Argon2id p=$p rejected (must be 1)');
    }
    final outLen = r.readU32();
    if (outLen != VaultFormat.kdfOutLen) {
      throw VaultFormatException('Unsupported KDF outLen: $outLen');
    }
    final localSecretFlag = r.readU8();
    if (localSecretFlag != 0x00) {
      throw VaultFormatException(
          'Unsupported localSecretFlag: $localSecretFlag');
    }
    final masterSalt = r.readBytes(16);
    final masterNonce = r.readBytes(24);
    final masterWrappedDek = r.readBytes(48);
    final recoverySlotRevision = r.readU64();
    final recoverySalt = r.readBytes(16);
    final recoveryNonce = r.readBytes(24);
    final recoveryWrappedDek = r.readBytes(48);
    r.ensureExactEnd();

    return VaultHeaderFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      vaultRootPubKey: vaultRootPubKey,
      masterSlotRevision: masterSlotRevision,
      argon2Version: argon2Ver,
      normVersion: normVer,
      mKiB: mKiB,
      t: t,
      p: p,
      outLen: outLen,
      localSecretFlag: localSecretFlag,
      masterSalt: masterSalt,
      masterNonce: masterNonce,
      masterWrappedDek: masterWrappedDek,
      recoverySlotRevision: recoverySlotRevision,
      recoverySalt: recoverySalt,
      recoveryNonce: recoveryNonce,
      recoveryWrappedDek: recoveryWrappedDek,
    );
  }

  String canonicalFilename(SodiumFfi sodium) {
    final hashPrefix = VaultFormat.hexLower(
        Uint8List.sublistView(sodium.sha256(encode()), 0, 16));
    return 'header.$headerRevision.$hashPrefix.bin';
  }
}

/// `YCE2` immutable entry object (RFC v2.4 §4.2.2).
class VaultEntryFile {
  VaultEntryFile({
    required this.dekEpoch,
    required this.objectId,
    required this.indexNonce,
    required this.indexCipherAndTag,
    required this.secretNonce,
    required this.secretCipherAndTag,
  });

  final int dekEpoch;
  final Uint8List objectId;
  final Uint8List indexNonce;
  final Uint8List indexCipherAndTag;
  final Uint8List secretNonce;
  final Uint8List secretCipherAndTag;

  Uint8List encode() {
    final w = VaultByteWriter()
      ..writeAscii('YCE2')
      ..writeU32(VaultFormat.formatVersion)
      ..writeU32(dekEpoch)
      ..writeBytes(objectId)
      ..writeBytes(indexNonce)
      ..writeU32(indexCipherAndTag.length)
      ..writeBytes(indexCipherAndTag)
      ..writeBytes(secretNonce)
      ..writeU32(secretCipherAndTag.length)
      ..writeBytes(secretCipherAndTag);
    return w.toBytes();
  }

  static VaultEntryFile decode(Uint8List raw) {
    final r = VaultByteReader(raw);
    final magic = r.readAscii(4);
    if (magic != 'YCE2') {
      throw VaultFormatException('Invalid YCE2 magic: $magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCE2 formatVersion: $ver');
    }
    final dekEpoch = r.readU32();
    final objectId = r.readBytes(16);
    final indexNonce = r.readBytes(24);
    final indexLen = r.readU32();
    if (indexLen < 16 || indexLen > VaultFormat.maxIndexCipherLen) {
      throw VaultFormatException('Invalid indexCipherLen: $indexLen');
    }
    final indexCipherAndTag = r.readBytes(indexLen);
    final secretNonce = r.readBytes(24);
    final secretLen = r.readU32();
    if (secretLen < 16 || secretLen > VaultFormat.maxSecretCipherLen) {
      throw VaultFormatException('Invalid secretCipherLen: $secretLen');
    }
    final secretCipherAndTag = r.readBytes(secretLen);
    r.ensureExactEnd();

    return VaultEntryFile(
      dekEpoch: dekEpoch,
      objectId: objectId,
      indexNonce: indexNonce,
      indexCipherAndTag: indexCipherAndTag,
      secretNonce: secretNonce,
      secretCipherAndTag: secretCipherAndTag,
    );
  }
}

/// `YCM2` signed immutable manifest envelope (RFC v2.4.2 §4.2.3).
class VaultManifestFile {
  VaultManifestFile({
    required this.vaultId,
    required this.dekEpoch,
    required this.headerRevision,
    required this.manifestId,
    required this.writerDeviceId,
    required this.writerIncarnation,
    required this.writerCounter,
    required this.sigKind,
    required this.nonce,
    required this.cipherAndTag,
    this.newDeviceEd25519PubKey,
    this.reanchorProofMac,
    required this.ed25519Sig,
  });

  static const int sigKindNormal = 0x01;
  static const int sigKindAuthChange = 0x02;
  static const int sigKindReanchorRoot = 0x03;
  static const int sigKindReanchorPwd = 0x04;

  final Uint8List vaultId;
  final int dekEpoch;
  final BigInt headerRevision;
  final Uint8List manifestId;
  final Uint8List writerDeviceId;
  final BigInt writerIncarnation;
  final BigInt writerCounter;
  final int sigKind;
  final Uint8List nonce;
  final Uint8List cipherAndTag;
  final Uint8List? newDeviceEd25519PubKey;
  final Uint8List? reanchorProofMac;
  final Uint8List ed25519Sig;

  /// `preProofBytes` per RFC v2.4.2 §4.2.3 (only `0x04` carries outer MAC proof).
  Uint8List buildPreProofBytes() {
    final w = VaultByteWriter()
      ..writeAscii('YCM2')
      ..writeU32(VaultFormat.formatVersion)
      ..writeBytes(vaultId)
      ..writeU32(dekEpoch)
      ..writeU64(headerRevision)
      ..writeBytes(manifestId)
      ..writeBytes(writerDeviceId)
      ..writeU64(writerIncarnation)
      ..writeU64(writerCounter)
      ..writeU8(sigKind)
      ..writeBytes(nonce)
      ..writeU32(cipherAndTag.length)
      ..writeBytes(cipherAndTag);
    if (sigKind == sigKindReanchorPwd) {
      w.writeBytes(newDeviceEd25519PubKey!);
    }
    return w.toBytes();
  }

  /// `preSigEnvelope = B[0 .. 113 + L_man + L_tail)` (hash target for `manifestHash`).
  Uint8List buildPreSigEnvelope() {
    final w = VaultByteWriter()..writeBytes(buildPreProofBytes());
    if (sigKind == sigKindReanchorPwd) {
      w.writeBytes(reanchorProofMac!);
    }
    return w.toBytes();
  }

  Uint8List computeManifestHash(SodiumFfi sodium) =>
      sodium.sha256(buildPreSigEnvelope());

  Uint8List encode() {
    final w = VaultByteWriter()
      ..writeBytes(buildPreSigEnvelope())
      ..writeBytes(ed25519Sig);
    return w.toBytes();
  }

  static VaultManifestFile decode(Uint8List raw) {
    final r = VaultByteReader(raw);
    final magic = r.readAscii(4);
    if (magic != 'YCM2') {
      throw VaultFormatException('Invalid YCM2 magic: $magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCM2 formatVersion: $ver');
    }
    final vaultId = r.readBytes(16);
    final dekEpoch = r.readU32();
    final headerRevision = r.readU64();
    final manifestId = r.readBytes(16);
    final writerDeviceId = r.readBytes(16);
    final writerIncarnation = r.readU64();
    final writerCounter = r.readU64();
    final sigKind = r.readU8();
    VaultFormat.signatureDomainForKind(sigKind); // validates sigKind
    final nonce = r.readBytes(24);
    final cipherLen = r.readU32();
    if (cipherLen < 16 || cipherLen > VaultFormat.maxManifestCipherLen) {
      throw VaultFormatException('Invalid manifest cipherLen: $cipherLen');
    }
    final cipherAndTag = r.readBytes(cipherLen);

    Uint8List? newPubKey;
    Uint8List? reanchorMac;

    if (sigKind == sigKindReanchorPwd) {
      newPubKey = r.readBytes(32);
      reanchorMac = r.readBytes(32);
    }

    final ed25519Sig = r.readBytes(64);
    r.ensureExactEnd();

    return VaultManifestFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      manifestId: manifestId,
      writerDeviceId: writerDeviceId,
      writerIncarnation: writerIncarnation,
      writerCounter: writerCounter,
      sigKind: sigKind,
      nonce: nonce,
      cipherAndTag: cipherAndTag,
      newDeviceEd25519PubKey: newPubKey,
      reanchorProofMac: reanchorMac,
      ed25519Sig: ed25519Sig,
    );
  }
}

/// `vault_state/counter_reserve.bin` (`YCCR`, RFC v2.4 H9).
class VaultCounterReserveFile {
  VaultCounterReserveFile({
    required this.vaultId,
    required this.selfIncarnation,
    required this.reservedCounter,
  });

  final Uint8List vaultId;
  final BigInt selfIncarnation;
  final BigInt reservedCounter;

  Uint8List _bodyBytes() {
    final w = VaultByteWriter()
      ..writeAscii('YCCR')
      ..writeU32(VaultFormat.formatVersion)
      ..writeBytes(vaultId)
      ..writeU64(selfIncarnation)
      ..writeU64(reservedCounter);
    return w.toBytes();
  }

  Uint8List encode(SodiumFfi sodium, Uint8List macKey32) {
    final body = _bodyBytes();
    final mac = sodium.hmacSha256(macKey32, body);
    return Uint8List.fromList(<int>[...body, ...mac]);
  }

  static VaultCounterReserveFile decodeAndVerify(
      SodiumFfi sodium, Uint8List macKey32, Uint8List raw) {
    if (raw.length != 72) {
      throw VaultFormatException(
          'YCCR must be 72 bytes, got ${raw.length}');
    }
    final body = Uint8List.sublistView(raw, 0, 40);
    final mac = Uint8List.sublistView(raw, 40, 72);
    if (!sodium.hmacSha256Verify(macKey32, body, mac)) {
      throw VaultFormatException('YCCR HMAC verification failed');
    }
    final r = VaultByteReader(raw);
    if (r.readAscii(4) != 'YCCR') {
      throw VaultFormatException('Invalid YCCR magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCCR version: $ver');
    }
    final vaultId = r.readBytes(16);
    final selfIncarnation = r.readU64();
    final reservedCounter = r.readU64();
    r.readBytes(32); // mac
    r.ensureExactEnd();
    return VaultCounterReserveFile(
      vaultId: vaultId,
      selfIncarnation: selfIncarnation,
      reservedCounter: reservedCounter,
    );
  }
}

/// `vault_state/HEAD.bin` (`YCHE`, pure Stage-2 atomic commit pointer, RFC v2.4 H9).
class VaultHeadFile {
  VaultHeadFile({
    required this.vaultId,
    required this.dekEpoch,
    required this.activeHeaderFile,
    required this.headManifestHashes,
  });

  final Uint8List vaultId;
  final int dekEpoch;
  final String activeHeaderFile;
  final List<Uint8List> headManifestHashes;

  Uint8List _bodyBytes() {
    if (!VaultFormat.activeHeaderFileRegex.hasMatch(activeHeaderFile)) {
      throw VaultFormatException(
          'activeHeaderFile failed whitelist: $activeHeaderFile');
    }
    final headerBytes = utf8.encode(activeHeaderFile);
    final w = VaultByteWriter()
      ..writeAscii('YCHE')
      ..writeU32(VaultFormat.formatVersion)
      ..writeBytes(vaultId)
      ..writeU32(dekEpoch)
      ..writeU16(headerBytes.length)
      ..writeBytes(headerBytes)
      ..writeU32(headManifestHashes.length);
    for (final h in headManifestHashes) {
      if (h.length != 32) {
        throw VaultFormatException('headManifestHash must be 32B');
      }
      w.writeBytes(h);
    }
    return w.toBytes();
  }

  Uint8List encode(SodiumFfi sodium, Uint8List macKey32) {
    final body = _bodyBytes();
    final mac = sodium.hmacSha256(macKey32, body);
    return Uint8List.fromList(<int>[...body, ...mac]);
  }

  static VaultHeadFile decodeAndVerify(
      SodiumFfi sodium, Uint8List macKey32, Uint8List raw) {
    if (raw.length < 66) {
      throw VaultFormatException('YCHE too short: ${raw.length}');
    }
    final bodyLen = raw.length - 32;
    final body = Uint8List.sublistView(raw, 0, bodyLen);
    final mac = Uint8List.sublistView(raw, bodyLen, raw.length);
    if (!sodium.hmacSha256Verify(macKey32, body, mac)) {
      throw VaultFormatException('YCHE HMAC verification failed');
    }
    final r = VaultByteReader(Uint8List.fromList(body));
    if (r.readAscii(4) != 'YCHE') {
      throw VaultFormatException('Invalid YCHE magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCHE version: $ver');
    }
    final vaultId = r.readBytes(16);
    final dekEpoch = r.readU32();
    final activeLen = r.readU16();
    final activeHeaderFile = utf8.decode(r.readBytes(activeLen));
    if (!VaultFormat.activeHeaderFileRegex.hasMatch(activeHeaderFile)) {
      throw VaultFormatException(
          'activeHeaderFile failed whitelist: $activeHeaderFile');
    }
    final headCount = r.readU32();
    if (headCount < 1 || headCount > 1024) {
      throw VaultFormatException('Invalid headCount: $headCount');
    }
    final hashes = <Uint8List>[];
    for (var i = 0; i < headCount; i++) {
      hashes.add(r.readBytes(32));
    }
    r.ensureExactEnd();
    return VaultHeadFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      activeHeaderFile: activeHeaderFile,
      headManifestHashes: hashes,
    );
  }
}

/// `vault_state/high_watermark.bin` (`YCHW`, decoupled from Track B & updates, RFC v2.4.1).
class VaultWatermarkFile {
  VaultWatermarkFile({
    required this.vaultId,
    required this.maxDekEpoch,
    required this.minHeaderRevision,
    required this.selfIncarnation,
    required this.selfLastCommittedCounter,
    required this.flags,
    required this.lastHeadHashes,
    Uint8List? trackBExtBytes,
  }) : trackBExtBytes = trackBExtBytes ?? Uint8List(0);

  static const int flagNeedsPeerCrossCheck = 0x01;

  final Uint8List vaultId;
  final int maxDekEpoch;
  final BigInt minHeaderRevision;
  final BigInt selfIncarnation;
  final BigInt selfLastCommittedCounter;
  final int flags;
  final List<Uint8List> lastHeadHashes;
  final Uint8List trackBExtBytes;

  Uint8List _bodyBytes() {
    final w = VaultByteWriter()
      ..writeAscii('YCHW')
      ..writeU32(VaultFormat.formatVersion)
      ..writeBytes(vaultId)
      ..writeU32(maxDekEpoch)
      ..writeU64(minHeaderRevision)
      ..writeU64(selfIncarnation)
      ..writeU64(selfLastCommittedCounter)
      ..writeU32(flags)
      ..writeU32(lastHeadHashes.length);
    for (final h in lastHeadHashes) {
      if (h.length != 32) {
        throw VaultFormatException('lastHeadHash must be 32B');
      }
      w.writeBytes(h);
    }
    w.writeU32(trackBExtBytes.length);
    w.writeBytes(trackBExtBytes);
    return w.toBytes();
  }

  Uint8List encode(SodiumFfi sodium, Uint8List macKey32) {
    final body = _bodyBytes();
    final mac = sodium.hmacSha256(macKey32, body);
    return Uint8List.fromList(<int>[...body, ...mac]);
  }

  /// Minimum 96B (`lastHeadCount == 0`, `trackBExtLen == 0`), 128B with 1 head hash.
  static VaultWatermarkFile decodeAndVerify(
      SodiumFfi sodium, Uint8List macKey32, Uint8List raw) {
    if (raw.length < 96) {
      throw VaultFormatException('YCHW too short: ${raw.length}');
    }
    final bodyLen = raw.length - 32;
    final body = Uint8List.sublistView(raw, 0, bodyLen);
    final mac = Uint8List.sublistView(raw, bodyLen, raw.length);
    if (!sodium.hmacSha256Verify(macKey32, body, mac)) {
      throw VaultFormatException('YCHW HMAC verification failed');
    }
    final r = VaultByteReader(Uint8List.fromList(body));
    if (r.readAscii(4) != 'YCHW') {
      throw VaultFormatException('Invalid YCHW magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCHW version: $ver');
    }
    final vaultId = r.readBytes(16);
    final maxDekEpoch = r.readU32();
    final minHeaderRevision = r.readU64();
    final selfIncarnation = r.readU64();
    final selfLastCommittedCounter = r.readU64();
    final flags = r.readU32();
    if ((flags & ~flagNeedsPeerCrossCheck) != 0) {
      throw VaultFormatException(
          'Unknown YCHW flags: 0x${flags.toRadixString(16)}');
    }
    final headCount = r.readU32();
    if (headCount > 1024) {
      throw VaultFormatException('Invalid lastHeadCount: $headCount');
    }
    final hashes = <Uint8List>[];
    for (var i = 0; i < headCount; i++) {
      hashes.add(r.readBytes(32));
    }
    final extLen = r.readU32();
    if (extLen > 1048576) {
      throw VaultFormatException('Invalid trackBExtLen: $extLen');
    }
    final ext = r.readBytes(extLen);
    r.ensureExactEnd();
    return VaultWatermarkFile(
      vaultId: vaultId,
      maxDekEpoch: maxDekEpoch,
      minHeaderRevision: minHeaderRevision,
      selfIncarnation: selfIncarnation,
      selfLastCommittedCounter: selfLastCommittedCounter,
      flags: flags,
      lastHeadHashes: hashes,
      trackBExtBytes: ext,
    );
  }
}

/// `update_state/app_update_state.bin` (`YCUS`, host-level anti-downgrade, RFC v2.4 Bug 3).
class AppUpdateStateFile {
  AppUpdateStateFile({
    required this.maxSeenBuildNumber,
    required this.lastCheckedUtcSec,
  });

  final int maxSeenBuildNumber;
  final BigInt lastCheckedUtcSec;

  Uint8List encode(SodiumFfi sodium, Uint8List macKey32) {
    final body = (VaultByteWriter()
          ..writeAscii('YCUS')
          ..writeU32(VaultFormat.formatVersion)
          ..writeU32(maxSeenBuildNumber)
          ..writeU64(lastCheckedUtcSec))
        .toBytes();
    final mac = sodium.hmacSha256(macKey32, body);
    return Uint8List.fromList(<int>[...body, ...mac]);
  }

  static AppUpdateStateFile decodeAndVerify(
      SodiumFfi sodium, Uint8List macKey32, Uint8List raw) {
    if (raw.length != 52) {
      throw VaultFormatException('YCUS must be 52 bytes, got ${raw.length}');
    }
    final body = Uint8List.sublistView(raw, 0, 20);
    final mac = Uint8List.sublistView(raw, 20, 52);
    if (!sodium.hmacSha256Verify(macKey32, body, mac)) {
      throw VaultFormatException('YCUS HMAC verification failed');
    }
    final r = VaultByteReader(raw);
    if (r.readAscii(4) != 'YCUS') {
      throw VaultFormatException('Invalid YCUS magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCUS version: $ver');
    }
    final maxBuild = r.readU32();
    final checkedSec = r.readU64();
    r.readBytes(32); // mac
    r.ensureExactEnd();
    return AppUpdateStateFile(
      maxSeenBuildNumber: maxBuild,
      lastCheckedUtcSec: checkedSec,
    );
  }
}

/// `.ycvault` cold-backup binary container (`YCV1`, RFC v2.4 §4.2.4).
class VaultColdArchive {
  VaultColdArchive._();

  static Uint8List encode(SodiumFfi sodium, Map<String, Uint8List> files) {
    if (files.length > VaultFormat.ycv1MaxFiles) {
      throw VaultFormatException('Too many files in YCV1: ${files.length}');
    }
    final sortedPaths = files.keys.toList()..sort();
    final w = VaultByteWriter()
      ..writeAscii('YCV1')
      ..writeU32(VaultFormat.formatVersion)
      ..writeU32(sortedPaths.length);

    var totalBytes = 0;
    for (final path in sortedPaths) {
      _validateArchivePath(path);
      final data = files[path]!;
      if (data.length > VaultFormat.ycv1MaxPerFileBytes) {
        throw VaultFormatException(
            'YCV1 file "$path" exceeds ${VaultFormat.ycv1MaxPerFileBytes} bytes');
      }
      totalBytes += data.length;
      if (totalBytes > VaultFormat.ycv1MaxTotalBytes) {
        throw VaultFormatException('YCV1 total size exceeds 256 MiB');
      }
      final pathBytes = utf8.encode(path);
      w.writeU16(pathBytes.length);
      w.writeBytes(pathBytes);
      w.writeU64(BigInt.from(data.length));
      w.writeBytes(data);
    }
    final body = w.toBytes();
    final digest = sodium.sha256(body);
    return Uint8List.fromList(<int>[...body, ...digest]);
  }

  static Map<String, Uint8List> decode(SodiumFfi sodium, Uint8List raw) {
    if (raw.length < 44) {
      throw VaultFormatException('YCV1 too short: ${raw.length}');
    }
    final bodyLen = raw.length - 32;
    final body = Uint8List.sublistView(raw, 0, bodyLen);
    final trailingHash = Uint8List.sublistView(raw, bodyLen, raw.length);
    final actualHash = sodium.sha256(body);
    if (!sodium.constantTimeEquals(actualHash, trailingHash)) {
      throw VaultFormatException('YCV1 SHA-256 corruption check failed');
    }

    final r = VaultByteReader(Uint8List.fromList(body));
    if (r.readAscii(4) != 'YCV1') {
      throw VaultFormatException('Invalid YCV1 magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCV1 version: $ver');
    }
    final fileCount = r.readU32();
    if (fileCount > VaultFormat.ycv1MaxFiles) {
      throw VaultFormatException('YCV1 fileCount exceeds limit: $fileCount');
    }

    final out = <String, Uint8List>{};
    var totalDataBytes = 0;
    for (var i = 0; i < fileCount; i++) {
      final pathLen = r.readU16();
      if (pathLen == 0 || pathLen > VaultFormat.ycv1MaxPathLen) {
        throw VaultFormatException('Invalid YCV1 pathLen: $pathLen');
      }
      final path = utf8.decode(r.readBytes(pathLen), allowMalformed: false);
      _validateArchivePath(path);
      if (out.containsKey(path)) {
        throw VaultFormatException('Duplicate YCV1 path: $path');
      }
      final dataLenBig = r.readU64();
      if (dataLenBig > BigInt.from(VaultFormat.ycv1MaxPerFileBytes)) {
        throw VaultFormatException('YCV1 file "$path" exceeds per-file limit');
      }
      final dataLen = dataLenBig.toInt();
      totalDataBytes += dataLen;
      if (totalDataBytes > VaultFormat.ycv1MaxTotalBytes) {
        throw VaultFormatException('YCV1 total bytes exceed 256 MiB');
      }
      out[path] = r.readBytes(dataLen);
    }
    r.ensureExactEnd();
    return out;
  }

  static void _validateArchivePath(String path) {
    if (path.length > VaultFormat.ycv1MaxPathLen ||
        path.contains('..') ||
        path.contains('\\') ||
        path.startsWith('/') ||
        !VaultFormat.ycv1PathRegex.hasMatch(path)) {
      throw VaultFormatException('Illegal YCV1 archive path: $path');
    }
  }
}
