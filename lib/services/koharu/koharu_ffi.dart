import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:path/path.dart' as p;

/// Mirrors `KoharuBytesBuf` in `rust/src/koharu_ffi.rs`.
final class _KoharuBytesBuf extends ffi.Struct {
  external ffi.Pointer<ffi.Uint8> ptr;
  @ffi.Size()
  external int len;
  @ffi.Size()
  external int cap;
  external ffi.Pointer<Utf8> error;
}

typedef _ProbeLocksNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _ProbeLocksDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);

typedef _ScanProjectsNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _ScanProjectsDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);

typedef _InspectProjectNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _InspectProjectDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);

typedef _GetPageSceneNative =
    ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Size);
typedef _GetPageSceneDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, int);

typedef _CompositePageRasterNative =
    _KoharuBytesBuf Function(ffi.Pointer<Utf8>, ffi.Size, ffi.Uint8);
typedef _CompositePageRasterDart =
    _KoharuBytesBuf Function(ffi.Pointer<Utf8>, int, int);

typedef _CreateOrAppendNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _CreateOrAppendDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);

typedef _FreeStringNative = ffi.Void Function(ffi.Pointer<Utf8>);
typedef _FreeStringDart = void Function(ffi.Pointer<Utf8>);

typedef _FreeBytesNative = ffi.Void Function(_KoharuBytesBuf);
typedef _FreeBytesDart = void Function(_KoharuBytesBuf);

class KoharuFfiException implements Exception {
  const KoharuFfiException(this.message);
  final String message;

  bool get isProjectLocked => message.contains('PROJECT_LOCKED');

  @override
  String toString() => message;
}

class _KoharuNativeBindings {
  _KoharuNativeBindings(ffi.DynamicLibrary lib)
    : probeLocks = lib
          .lookup<ffi.NativeFunction<_ProbeLocksNative>>('koharu_probe_locks')
          .asFunction(),
      scanProjects = lib
          .lookup<ffi.NativeFunction<_ScanProjectsNative>>(
            'koharu_scan_projects',
          )
          .asFunction(),
      inspectProject = lib
          .lookup<ffi.NativeFunction<_InspectProjectNative>>(
            'koharu_inspect_project',
          )
          .asFunction(),
      getPageScene = lib
          .lookup<ffi.NativeFunction<_GetPageSceneNative>>(
            'koharu_get_page_scene',
          )
          .asFunction(),
      compositePageRaster = lib
          .lookup<ffi.NativeFunction<_CompositePageRasterNative>>(
            'koharu_composite_page_raster',
          )
          .asFunction(),
      createOrAppendProject = lib
          .lookup<ffi.NativeFunction<_CreateOrAppendNative>>(
            'koharu_create_or_append_project',
          )
          .asFunction(),
      freeString = lib
          .lookup<ffi.NativeFunction<_FreeStringNative>>('koharu_free_string')
          .asFunction(),
      freeBytes = lib
          .lookup<ffi.NativeFunction<_FreeBytesNative>>('koharu_free_bytes')
          .asFunction();

  final _ProbeLocksDart probeLocks;
  final _ScanProjectsDart scanProjects;
  final _InspectProjectDart inspectProject;
  final _GetPageSceneDart getPageScene;
  final _CompositePageRasterDart compositePageRaster;
  final _CreateOrAppendDart createOrAppendProject;
  final _FreeStringDart freeString;
  final _FreeBytesDart freeBytes;

  static ffi.DynamicLibrary openLibrary({String? overrideLibraryPath}) {
    if (overrideLibraryPath != null && overrideLibraryPath.isNotEmpty) {
      return ffi.DynamicLibrary.open(overrideLibraryPath);
    }

    if (Platform.isMacOS || Platform.isIOS) {
      final execDir = p.dirname(Platform.resolvedExecutable);
      final home = (Platform.environment['HOME'] ?? '').trim();
      final dylibCandidates = [
        p.normalize(
          p.join(execDir, '..', 'Frameworks', 'libkoharu_bridge.dylib'),
        ),
        p.normalize(p.join(execDir, 'libkoharu_bridge.dylib')),
        p.join(
          Directory.current.path,
          'rust',
          'koharu_bridge',
          'target',
          'release',
          'libkoharu_bridge.dylib',
        ),
        p.join(
          Directory.current.path,
          'rust',
          'koharu_bridge',
          'target',
          'debug',
          'libkoharu_bridge.dylib',
        ),
        if (home.isNotEmpty)
          p.join(
            home,
            'Documents',
            'AnymeX',
            'better-anymex',
            'rust',
            'koharu_bridge',
            'target',
            'release',
            'libkoharu_bridge.dylib',
          ),
        'libkoharu_bridge.dylib',
      ];
      for (final path in dylibCandidates) {
        try {
          if (path.contains(Platform.pathSeparator) &&
              !File(path).existsSync()) {
            continue;
          }
          final lib = ffi.DynamicLibrary.open(path);
          lib.lookup('koharu_scan_projects');
          return lib;
        } catch (_) {}
      }

      try {
        final proc = ffi.DynamicLibrary.process();
        proc.lookup('koharu_scan_projects');
        return proc;
      } catch (_) {}
      throw const KoharuFfiException(
        'libkoharu_bridge.dylib not found. Rebuild with scripts/rebuild-install.sh.',
      );
    }

    if (Platform.isWindows) {
      return ffi.DynamicLibrary.open('koharu_bridge.dll');
    }
    return ffi.DynamicLibrary.open('libkoharu_bridge.so');
  }
}

/// Asynchronous, isolate-backed Dart interface to the native Rust `.khr` project codec.
class KoharuNativeBridge {
  const KoharuNativeBridge({this.overrideLibraryPath});

  final String? overrideLibraryPath;

  Future<List<KoharuProjectLockProbe>> probeProjectLocks(String projectsDir) {
    final libPath = overrideLibraryPath;
    return Isolate.run(() {
      final raw = _callStringFn(
        libPath: libPath,
        arg: projectsDir,
        fn: (b, ptr) => b.probeLocks(ptr),
      );
      final data = _unwrapEnvelope(raw);
      if (data is! List) return const <KoharuProjectLockProbe>[];
      return data
          .whereType<Map<String, dynamic>>()
          .map(KoharuProjectLockProbe.fromJson)
          .toList(growable: false);
    });
  }

  Future<List<KoharuProjectInfo>> scanProjects(String projectsDir) {
    final libPath = overrideLibraryPath;
    return Isolate.run(() {
      final raw = _callStringFn(
        libPath: libPath,
        arg: projectsDir,
        fn: (b, ptr) => b.scanProjects(ptr),
      );
      final data = _unwrapEnvelope(raw);
      if (data is! List) return const <KoharuProjectInfo>[];
      return data
          .whereType<Map<String, dynamic>>()
          .map(KoharuProjectInfo.fromRustJson)
          .toList(growable: false);
    });
  }

  Future<KoharuProjectInfo> inspectProject(String projectPath) {
    final libPath = overrideLibraryPath;
    return Isolate.run(() {
      final raw = _callStringFn(
        libPath: libPath,
        arg: projectPath,
        fn: (b, ptr) => b.inspectProject(ptr),
      );
      final data = _unwrapEnvelope(raw);
      if (data is! Map<String, dynamic>) {
        throw const KoharuFfiException('Unexpected project inspection payload');
      }
      return KoharuProjectInfo.fromRustJson(data);
    });
  }

  Future<KoharuPageScene> getPageScene(String projectPath, int pageIndex) {
    final libPath = overrideLibraryPath;
    return Isolate.run(() {
      final bindings = _KoharuNativeBindings(
        _KoharuNativeBindings.openLibrary(overrideLibraryPath: libPath),
      );
      final cPath = projectPath.toNativeUtf8();
      ffi.Pointer<Utf8>? outPtr;
      try {
        outPtr = bindings.getPageScene(cPath, pageIndex);
        final raw = outPtr.toDartString();
        final data = _unwrapEnvelope(raw);
        if (data is! Map<String, dynamic>) {
          throw const KoharuFfiException('Unexpected page scene payload');
        }
        return KoharuPageScene.fromJson(data);
      } finally {
        malloc.free(cPath);
        if (outPtr != null && outPtr != ffi.nullptr) {
          bindings.freeString(outPtr);
        }
      }
    });
  }

  Future<Uint8List> compositePageRaster(
    String projectPath,
    int pageIndex, {
    bool includeOverlays = true,
  }) {
    final libPath = overrideLibraryPath;
    return Isolate.run(() {
      final bindings = _KoharuNativeBindings(
        _KoharuNativeBindings.openLibrary(overrideLibraryPath: libPath),
      );
      final cPath = projectPath.toNativeUtf8();
      _KoharuBytesBuf? buf;
      try {
        buf = bindings.compositePageRaster(
          cPath,
          pageIndex,
          includeOverlays ? 1 : 0,
        );
        if (buf.error != ffi.nullptr) {
          throw KoharuFfiException(buf.error.toDartString());
        }
        if (buf.ptr == ffi.nullptr || buf.len == 0) {
          throw const KoharuFfiException('Empty composited raster buffer');
        }
        // Copy bytes into Dart-owned Uint8List before freeing Rust Vec.
        return Uint8List.fromList(buf.ptr.asTypedList(buf.len));
      } finally {
        malloc.free(cPath);
        if (buf != null) {
          bindings.freeBytes(buf);
        }
      }
    });
  }

  Future<KoharuWriteResult> createOrAppendProject({
    required String projectPath,
    required List<({String label, String filePath})> pages,
    bool appendIfExists = true,
    bool skipDuplicates = true,
  }) {
    final libPath = overrideLibraryPath;
    final requestJson = jsonEncode({
      'projectPath': projectPath,
      'appendIfExists': appendIfExists,
      'skipDuplicates': skipDuplicates,
      'pages': [
        for (final page in pages)
          {'label': page.label, 'filePath': page.filePath},
      ],
    });
    return Isolate.run(() {
      final raw = _callStringFn(
        libPath: libPath,
        arg: requestJson,
        fn: (b, ptr) => b.createOrAppendProject(ptr),
      );
      final data = _unwrapEnvelope(raw);
      if (data is! Map<String, dynamic>) {
        throw const KoharuFfiException('Unexpected write result payload');
      }
      return KoharuWriteResult.fromJson(data);
    });
  }

  static String _callStringFn({
    required String? libPath,
    required String arg,
    required ffi.Pointer<Utf8> Function(
      _KoharuNativeBindings bindings,
      ffi.Pointer<Utf8> ptr,
    )
    fn,
  }) {
    final bindings = _KoharuNativeBindings(
      _KoharuNativeBindings.openLibrary(overrideLibraryPath: libPath),
    );
    final cArg = arg.toNativeUtf8();
    ffi.Pointer<Utf8>? outPtr;
    try {
      outPtr = fn(bindings, cArg);
      return outPtr.toDartString();
    } finally {
      malloc.free(cArg);
      if (outPtr != null && outPtr != ffi.nullptr) {
        bindings.freeString(outPtr);
      }
    }
  }

  static Object? _unwrapEnvelope(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const KoharuFfiException('Malformed FFI response');
    }
    if (decoded['ok'] != true) {
      throw KoharuFfiException(
        decoded['error'] as String? ?? 'Unknown Koharu native error',
      );
    }
    return decoded['data'];
  }
}
