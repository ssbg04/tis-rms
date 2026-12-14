import 'dart:ffi' show Abi;
import 'dart:io' show Platform, File, Directory, Process, ProcessStartMode, exit;
import 'package:crypto/crypto.dart' show sha256;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';
import '../network/api_constants.dart';

/// Structured information about an available app update.
class AppUpdateInfo {
  final String currentVersion;
  final String latestVersion;
  final bool hasUpdate;
  final String releaseTitle;
  final String releaseNotes;
  final String htmlUrl;
  final String? downloadUrl;
  final String? fallbackDownloadUrl;
  final String? expectedSha256;
  final bool isLanCached;
  final String? assetName;
  final String? architecture;
  final DateTime? publishedAt;

  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.hasUpdate,
    required this.releaseTitle,
    required this.releaseNotes,
    required this.htmlUrl,
    this.downloadUrl,
    this.fallbackDownloadUrl,
    this.expectedSha256,
    this.isLanCached = false,
    this.assetName,
    this.architecture,
    this.publishedAt,
  });
}

class AppUpdateService {
  static const String _repoReleasesUrl =
      'https://api.github.com/repos/ssbg04/tis-rms/releases/latest';

  /// Fallback version if PackageInfo fails to resolve on platform.
  static const String defaultFallbackVersion = '1.0.22';

  /// Detects the target CPU architecture on Android devices.
  /// Returns 'arm64', 'arm32', 'x86_64', or 'x86'.
  static Future<String?> getAndroidArchitecture() async {
    if (kIsWeb || !Platform.isAndroid) return null;

    try {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      final supportedAbis = androidInfo.supportedAbis.map((a) => a.toLowerCase()).toList();
      final supported64BitAbis = androidInfo.supported64BitAbis.map((a) => a.toLowerCase()).toList();

      // Check 64-bit ARM first (arm64-v8a)
      if (supported64BitAbis.any((abi) => abi.contains('arm64') || abi.contains('aarch64')) ||
          supportedAbis.any((abi) => abi.contains('arm64') || abi.contains('aarch64'))) {
        return 'arm64';
      }

      // Check 64-bit x86 (x86_64)
      if (supported64BitAbis.any((abi) => abi.contains('x86_64')) ||
          supportedAbis.any((abi) => abi.contains('x86_64'))) {
        return 'x86_64';
      }

      // Check 32-bit ARM (armeabi-v7a / armeabi)
      if (supportedAbis.any((abi) => abi.contains('armeabi') || abi.contains('armv7') || abi.contains('armv8l'))) {
        return 'arm32';
      }

      // Check 32-bit x86
      if (supportedAbis.any((abi) => abi.contains('x86'))) {
        return 'x86';
      }
    } catch (e) {
      debugPrint('[AppUpdateService] DeviceInfoPlugin architecture query failed: $e');
    }

    // Fallback to dart:ffi Abi.current()
    try {
      final currentAbi = Abi.current();
      if (currentAbi == Abi.androidArm64) return 'arm64';
      if (currentAbi == Abi.androidArm) return 'arm32';
      if (currentAbi == Abi.androidX64) return 'x86_64';
      if (currentAbi == Abi.androidIA32) return 'x86';
    } catch (_) {}

    return null;
  }

  /// Checks GitHub repository for the latest release tag and compares with installed version.
  static Future<AppUpdateInfo?> checkForUpdate({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      // 1. Get current installed app version
      String currentVersion = defaultFallbackVersion;
      String currentBuild = '0';

      try {
        final packageInfo = await PackageInfo.fromPlatform();
        if (packageInfo.version.trim().isNotEmpty) {
          currentVersion = packageInfo.version.trim();
        }
        if (packageInfo.buildNumber.trim().isNotEmpty) {
          currentBuild = packageInfo.buildNumber.trim();
        }
      } catch (e) {
        debugPrint('[AppUpdateService] PackageInfo failed, using fallback $defaultFallbackVersion: $e');
      }

      // 2. Fetch latest release: try local TIS RMS Server LAN cache first, fall back to GitHub Releases API
      final dio = Dio(
        BaseOptions(
          connectTimeout: timeout,
          receiveTimeout: timeout,
          headers: {
            'Accept': 'application/vnd.github.v3+json',
            'User-Agent': 'TIS_RMS_Client',
          },
        ),
      );

      Map<String, dynamic>? data;
      try {
        final serverBase = ApiConstants.baseUrl;
        if (serverBase.startsWith('http')) {
          final lanRes = await dio.get<Map<String, dynamic>>(
            '$serverBase/updates/latest',
            options: Options(
              sendTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 4),
            ),
          );
          if (lanRes.statusCode == 200 && lanRes.data != null) {
            data = lanRes.data;
          }
        }
      } catch (e) {
        debugPrint('[AppUpdateService] LAN update metadata check skipped, falling back to GitHub: $e');
      }

      if (data == null) {
        final response = await dio.get<Map<String, dynamic>>(_repoReleasesUrl);
        if (response.statusCode != 200 || response.data == null) {
          return null;
        }
        data = response.data!;
      }

      final rawTagName = (data['tag_name'] as String? ?? '').trim();
      if (rawTagName.isEmpty) return null;

      final releaseTitle = (data['name'] as String? ?? rawTagName).trim();
      final releaseNotes = (data['body'] as String? ?? '').trim();
      final htmlUrl = (data['html_url'] as String? ?? 'https://github.com/ssbg04/tis-rms/releases').trim();
      DateTime? publishedAt;
      if (data['published_at'] != null) {
        publishedAt = DateTime.tryParse(data['published_at'].toString());
      }

      // 3. Resolve platform- and architecture-specific download asset
      String? downloadUrl;
      String? fallbackDownloadUrl;
      String? expectedSha256;
      bool isLanCached = false;
      String? assetName;
      String? detectedArch;

      final assets = data['assets'] as List<dynamic>? ?? [];
      final isWindows = !kIsWeb && Platform.isWindows;
      final isAndroid = !kIsWeb && Platform.isAndroid;

      Map<String, dynamic>? chosenAsset;

      if (isWindows) {
        detectedArch = 'x64';
        for (final asset in assets) {
          if (asset is Map<String, dynamic>) {
            final name = (asset['name'] as String? ?? '').toLowerCase();
            if (name.endsWith('.exe')) {
              chosenAsset = asset;
              break;
            }
          }
        }
      } else if (isAndroid) {
        detectedArch = await getAndroidArchitecture();
        debugPrint('[AppUpdateService] Detected Android architecture: $detectedArch');

        final apkAssets = <Map<String, dynamic>>[];
        for (final asset in assets) {
          if (asset is Map<String, dynamic>) {
            final name = (asset['name'] as String? ?? '').toLowerCase();
            if (name.endsWith('.apk')) {
              apkAssets.add(asset);
            }
          }
        }

        Map<String, dynamic>? selectedAsset;

        if (detectedArch == 'arm64') {
          // Look for 64-bit APK (e.g. TIS_RMS_64_*.apk, app-arm64-v8a-release.apk)
          selectedAsset = apkAssets.firstWhere(
            (a) {
              final n = (a['name'] as String? ?? '').toLowerCase();
              return n.contains('arm64') ||
                  n.contains('aarch64') ||
                  n.contains('tis_rms_64') ||
                  RegExp(r'(^|[^0-9])64([^0-9]|$)').hasMatch(n);
            },
            orElse: () => <String, dynamic>{},
          );
        } else if (detectedArch == 'arm32') {
          // Look for 32-bit APK (e.g. TIS_RMS_32bit_*.apk, app-armeabi-v7a-release.apk)
          selectedAsset = apkAssets.firstWhere(
            (a) {
              final n = (a['name'] as String? ?? '').toLowerCase();
              return n.contains('32bit') ||
                  n.contains('armeabi') ||
                  n.contains('v7a') ||
                  n.contains('armv7') ||
                  n.contains('tis_rms_32') ||
                  RegExp(r'(^|[^0-9])32([^0-9]|$)').hasMatch(n);
            },
            orElse: () => <String, dynamic>{},
          );
        } else if (detectedArch == 'x86_64') {
          selectedAsset = apkAssets.firstWhere(
            (a) {
              final n = (a['name'] as String? ?? '').toLowerCase();
              return n.contains('x86_64') || n.contains('x64');
            },
            orElse: () => <String, dynamic>{},
          );
        }

        // If no architecture-specific APK found, fallback to universal APK
        if (selectedAsset == null || selectedAsset.isEmpty) {
          selectedAsset = apkAssets.firstWhere(
            (a) {
              final n = (a['name'] as String? ?? '').toLowerCase();
              return n.contains('universal');
            },
            orElse: () => <String, dynamic>{},
          );
        }

        // If still not found, fallback to first available APK
        if (selectedAsset.isEmpty && apkAssets.isNotEmpty) {
          selectedAsset = apkAssets.first;
        }

        if (selectedAsset.isNotEmpty) {
          chosenAsset = selectedAsset;
        }
      }

      if (chosenAsset != null) {
        final browserUrl = chosenAsset['browser_download_url'] as String?;
        final lanPath = chosenAsset['lan_download_path'] as String?;
        assetName = chosenAsset['name'] as String?;
        expectedSha256 = chosenAsset['sha256'] as String?;
        isLanCached = chosenAsset['cached'] == true;

        if (lanPath != null && lanPath.isNotEmpty && ApiConstants.baseUrl.startsWith('http')) {
          downloadUrl = '${ApiConstants.baseUrl}$lanPath';
          fallbackDownloadUrl = browserUrl;
        } else {
          downloadUrl = browserUrl;
        }
      }

      // Fallback download URL to html release page if no specific asset found
      downloadUrl ??= htmlUrl;

      // 4. Compare versions
      final hasUpdate = isRemoteNewer(
        remoteTag: rawTagName,
        currentVersion: currentVersion,
        currentBuild: currentBuild,
      );

      final info = AppUpdateInfo(
        currentVersion: currentVersion,
        latestVersion: rawTagName,
        hasUpdate: hasUpdate,
        releaseTitle: releaseTitle,
        releaseNotes: releaseNotes,
        htmlUrl: htmlUrl,
        downloadUrl: downloadUrl,
        fallbackDownloadUrl: fallbackDownloadUrl,
        expectedSha256: expectedSha256,
        isLanCached: isLanCached,
        assetName: assetName,
        architecture: detectedArch,
        publishedAt: publishedAt,
      );

      // Quietly pre-download the installer in the background so "Install Now" is instant
      if (hasUpdate && !kIsWeb && (isWindows || isAndroid)) {
        preDownloadInBackground(info);
      }

      return info;
    } catch (e) {
      debugPrint('[AppUpdateService] Update check failed: $e');
      return null;
    }
  }

  /// Determines whether [remoteTag] (e.g. "v1.0.23") is newer than [currentVersion] (e.g. "1.0.22").
  static bool isRemoteNewer({
    required String remoteTag,
    required String currentVersion,
    String currentBuild = '0',
  }) {
    final cleanRemote = remoteTag.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final cleanCurrent = currentVersion.trim().replaceFirst(RegExp(r'^[vV]'), '');

    final remoteParts = cleanRemote.split('+');
    final currentParts = cleanCurrent.split('+');

    final remoteSemVer = remoteParts[0].split('.');
    final currentSemVer = currentParts[0].split('.');

    for (int i = 0; i < 3; i++) {
      final rNum = i < remoteSemVer.length ? int.tryParse(remoteSemVer[i]) ?? 0 : 0;
      final cNum = i < currentSemVer.length ? int.tryParse(currentSemVer[i]) ?? 0 : 0;

      if (rNum > cNum) return true;
      if (rNum < cNum) return false;
    }

    // If semvers match, check build number if available
    final remoteBuildNum = remoteParts.length > 1 ? int.tryParse(remoteParts[1]) : null;
    final currentBuildNum = int.tryParse(currentBuild) ??
        (currentParts.length > 1 ? int.tryParse(currentParts[1]) : null);

    if (remoteBuildNum != null && currentBuildNum != null) {
      return remoteBuildNum > currentBuildNum;
    }

    return false;
  }

  static final Map<String, String> _preDownloadedPaths = <String, String>{};
  static final Map<String, Future<String?>> _inFlightPreDownloads = <String, Future<String?>>{};

  /// Returns the local path if [info] has already been pre-downloaded and verified on disk.
  static Future<String?> getPreDownloadedFilePath(AppUpdateInfo info) async {
    if (kIsWeb) return null;
    final cachedPath = _preDownloadedPaths[info.latestVersion];
    if (cachedPath != null && await File(cachedPath).exists()) {
      return cachedPath;
    }
    return null;
  }

  /// Quietly downloads and verifies [info] in the background without interrupting the user.
  static Future<String?> preDownloadInBackground(AppUpdateInfo info) {
    if (kIsWeb) return Future.value(null);
    final url = info.downloadUrl;
    final assetName = info.assetName;
    if (url == null || url.isEmpty || assetName == null || assetName.isEmpty) {
      return Future.value(null);
    }
    if (_preDownloadedPaths.containsKey(info.latestVersion)) {
      return getPreDownloadedFilePath(info);
    }
    if (_inFlightPreDownloads.containsKey(info.latestVersion)) {
      return _inFlightPreDownloads[info.latestVersion]!;
    }

    final future = () async {
      try {
        final savedPath = await downloadUpdateFile(
          downloadUrl: url,
          fallbackDownloadUrl: info.fallbackDownloadUrl,
          expectedSha256: info.expectedSha256,
          fileName: assetName,
          onProgress: (_, _) {},
        );
        _preDownloadedPaths[info.latestVersion] = savedPath;
        debugPrint('[AppUpdateService] Background pre-download ready: $savedPath');
        return savedPath;
      } catch (e) {
        debugPrint('[AppUpdateService] Background pre-download skipped: $e');
        return null;
      } finally {
        _inFlightPreDownloads.remove(info.latestVersion);
      }
    }();

    _inFlightPreDownloads[info.latestVersion] = future;
    return future;
  }

  static Future<bool> _verifyFileSha256(String filePath, String expectedHex) async {
    final normalized = expectedHex.trim().toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(normalized)) return true;
    final digest = await sha256.bind(File(filePath).openRead()).first;
    return digest.toString().toLowerCase() == normalized;
  }

  /// Downloads the update installer file directly in-app with progress reporting,
  /// LAN-to-GitHub fallback, and SHA-256 verification when provided.
  /// Returns the absolute path to the downloaded file.
  static Future<String> downloadUpdateFile({
    required String downloadUrl,
    String? fallbackDownloadUrl,
    String? expectedSha256,
    required String fileName,
    required void Function(int received, int total) onProgress,
    CancelToken? cancelToken,
  }) async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(minutes: 15),
        headers: {
          'Accept': '*/*',
          'User-Agent': 'TIS_RMS_Client',
        },
        followRedirects: true,
        maxRedirects: 8,
      ),
    );

    Directory targetDir;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        // Use getExternalStorageDirectory() which maps to Android's context.getExternalFilesDir(null).
        // Storing in the app's external files directory is explicitly recognized by OpenFilex and FileProvider,
        // preventing false-positive MANAGE_EXTERNAL_STORAGE permission checks on Android 11+ (API 30+).
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          targetDir = extDir;
        } else {
          targetDir = await getTemporaryDirectory();
        }
      } catch (_) {
        targetDir = await getTemporaryDirectory();
      }
    } else {
      targetDir = await getTemporaryDirectory();
    }

    final updatesDir = Directory('${targetDir.path}/updates');
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }

    final sanitizedName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final savePath = '${updatesDir.path}/$sanitizedName';

    // Pre-clean old/stale update installers so multiple versions don't accumulate
    try {
      if (await updatesDir.exists()) {
        final entries = updatesDir.listSync(recursive: false, followLinks: false);
        for (final entry in entries) {
          if (entry is File) {
            try {
              await entry.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    // Delete incomplete/old update file if present
    final existingFile = File(savePath);
    if (await existingFile.exists()) {
      try {
        await existingFile.delete();
      } catch (_) {}
    }

    Response<dynamic> response;
    try {
      response = await dio.download(
        downloadUrl,
        savePath,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
        deleteOnError: true,
      );
    } catch (e) {
      if (cancelToken?.isCancelled == true ||
          fallbackDownloadUrl == null ||
          fallbackDownloadUrl.isEmpty ||
          fallbackDownloadUrl == downloadUrl) {
        rethrow;
      }
      debugPrint('[AppUpdateService] Primary update download failed, falling back to GitHub: $e');
      response = await dio.download(
        fallbackDownloadUrl,
        savePath,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
        deleteOnError: true,
      );
    }

    final headerSha = response.headers.value('x-file-sha256');
    final shaToVerify = (headerSha != null && headerSha.isNotEmpty)
        ? headerSha
        : expectedSha256;
    if (shaToVerify != null && shaToVerify.isNotEmpty) {
      final valid = await _verifyFileSha256(savePath, shaToVerify);
      if (!valid) {
        try {
          await File(savePath).delete();
        } catch (_) {}
        throw Exception('Downloaded update failed SHA-256 integrity verification. Please retry.');
      }
    }

    return savePath;
  }

  /// Installs or launches the downloaded installer.
  /// On Android: Prompts the user to install via default Android package installer.
  /// On Windows: Launches the installer executable detached and closes the Windows app.
  static Future<void> installDownloadedUpdate(String filePath, {String? targetVersion}) async {
    var file = File(filePath);
    if (!await file.exists()) {
      throw Exception('Downloaded installer file does not exist at $filePath');
    }

    if (targetVersion != null && targetVersion.isNotEmpty) {
      await recordPendingUpdateVersion(targetVersion);
    } else {
      final fileName = file.uri.pathSegments.isNotEmpty ? file.uri.pathSegments.last : '';
      final match = RegExp(r'v?(\d+\.\d+\.\d+)').firstMatch(fileName);
      if (match != null) {
        await recordPendingUpdateVersion(match.group(0)!);
      }
    }

    if (!kIsWeb && Platform.isAndroid) {
      // Ensure file is in getExternalStorageDirectory() so OpenFilex and FileProvider
      // can serve it to the Android Package Installer without triggering MANAGE_EXTERNAL_STORAGE.
      try {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          final updatesDir = Directory('${extDir.path}/updates');
          if (!await updatesDir.exists()) {
            await updatesDir.create(recursive: true);
          }
          final fileName = file.uri.pathSegments.isNotEmpty
              ? file.uri.pathSegments.last
              : 'update.apk';
          final targetPath = '${updatesDir.path}/$fileName';
          if (file.path != targetPath) {
            final copied = await file.copy(targetPath);
            file = copied;
            filePath = copied.path;
          }
        }
      } catch (e) {
        debugPrint('[AppUpdateService] Relocating update file warning: $e');
      }

      // Check REQUEST_INSTALL_PACKAGES ("Install unknown apps") permission on Android
      try {
        var installPermStatus = await Permission.requestInstallPackages.status;
        if (!installPermStatus.isGranted) {
          installPermStatus = await Permission.requestInstallPackages.request();
        }
        if (!installPermStatus.isGranted) {
          throw Exception(
            'Installation permission denied. Please allow "Install unknown apps" for TIS RMS in Android Settings.',
          );
        }
      } catch (e) {
        if (e.toString().contains('Installation permission denied')) {
          rethrow;
        }
        debugPrint('[AppUpdateService] Permission request warning: $e');
      }

      // Launch Android's default package installer via OpenFilex
      final result = await OpenFilex.open(
        filePath,
        type: 'application/vnd.android.package-archive',
      );
      debugPrint('[AppUpdateService] OpenFilex result: ${result.type} - ${result.message}');

      if (result.type == ResultType.permissionDenied) {
        if (result.message.contains('MANAGE_EXTERNAL_STORAGE')) {
          throw Exception(
            'Storage permission error while accessing update file. Please restart the app and try again.',
          );
        }
        throw Exception(
          'Installation permission denied. Please allow "Install unknown apps" for TIS RMS in Android Settings.',
        );
      } else if (result.type == ResultType.fileNotFound) {
        throw Exception('The update installer file could not be found.');
      } else if (result.type == ResultType.error) {
        throw Exception(result.message.isNotEmpty ? result.message : 'Failed to launch installer.');
      }
    } else if (!kIsWeb && Platform.isWindows) {
      // Windows: launch Inno Setup silently with auto-close & auto-relaunch, then exit cleanly
      await Process.start(
        filePath,
        const [
          '/SILENT',
          '/SUPPRESSMSGBOXES',
          '/CLOSEAPPLICATIONS',
          '/RESTARTAPPLICATIONS',
        ],
        mode: ProcessStartMode.detached,
      );

      // Brief pause to allow the installer process to initialize
      await Future.delayed(const Duration(milliseconds: 500));

      try {
        await windowManager.destroy();
      } catch (_) {}

      exit(0);
    } else {
      // Generic fallback
      await OpenFilex.open(filePath);
    }
  }

  static const String _pendingUpdateVersionKey = 'pref_pending_update_version';

  /// Records the version of the installer being launched so the app can auto-clear
  /// the installer cache after successful installation on next app startup.
  static Future<void> recordPendingUpdateVersion(String version) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingUpdateVersionKey, version.trim());
    } catch (e) {
      debugPrint('[AppUpdateService] Failed to record pending update version: $e');
    }
  }

  /// Returns all potential directories where APK or Windows installer files may be cached.
  static Future<List<Directory>> getInstallerCacheDirectories() async {
    if (kIsWeb) return const [];
    final dirs = <Directory>[];

    // 1. Temporary directory updates/
    try {
      final tempDir = await getTemporaryDirectory();
      dirs.add(Directory('${tempDir.path}/updates'));
    } catch (_) {}

    // 2. Application cache directory updates/
    try {
      final appCacheDir = await getApplicationCacheDirectory();
      dirs.add(Directory('${appCacheDir.path}/updates'));
    } catch (_) {}

    // 3. Android external storage updates/
    if (Platform.isAndroid) {
      try {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          dirs.add(Directory('${extDir.path}/updates'));
        }
      } catch (_) {}

      try {
        final extCacheDirs = await getExternalCacheDirectories();
        if (extCacheDirs != null) {
          for (final d in extCacheDirs) {
            dirs.add(Directory('${d.path}/updates'));
          }
        }
      } catch (_) {}
    }

    return dirs;
  }

  /// Returns a list of all installer cache files (APKs, EXEs, and partial downloads).
  static Future<List<File>> getInstallerCacheFiles() async {
    if (kIsWeb) return const [];
    final files = <File>[];
    final seenPaths = <String>{};

    final updateDirs = await getInstallerCacheDirectories();
    for (final dir in updateDirs) {
      if (await dir.exists()) {
        try {
          final entries = dir.listSync(recursive: true, followLinks: false);
          for (final entity in entries) {
            if (entity is File) {
              if (seenPaths.add(entity.path)) {
                files.add(entity);
              }
            }
          }
        } catch (e) {
          debugPrint('[AppUpdateService] Error listing update dir ${dir.path}: $e');
        }
      }
    }

    // Also inspect temp root for any orphaned installer files
    try {
      final tempDir = await getTemporaryDirectory();
      if (await tempDir.exists()) {
        final entries = tempDir.listSync(recursive: false, followLinks: false);
        for (final entity in entries) {
          if (entity is File) {
            final lower = entity.path.toLowerCase();
            if (lower.endsWith('.apk') ||
                (lower.endsWith('.exe') &&
                    (lower.contains('tis_rms') ||
                        lower.contains('setup') ||
                        lower.contains('update')))) {
              if (seenPaths.add(entity.path)) {
                files.add(entity);
              }
            }
          }
        }
      }
    } catch (_) {}

    // Also on Android inspect extDir root for orphaned APKs
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null && await extDir.exists()) {
          final entries = extDir.listSync(recursive: false, followLinks: false);
          for (final entity in entries) {
            if (entity is File && entity.path.toLowerCase().endsWith('.apk')) {
              if (seenPaths.add(entity.path)) {
                files.add(entity);
              }
            }
          }
        }
      } catch (_) {}
    }

    return files;
  }

  /// Calculates the total size in bytes of all cached installer files.
  static Future<int> getInstallerCacheSizeBytes() async {
    if (kIsWeb) return 0;
    try {
      final files = await getInstallerCacheFiles();
      int total = 0;
      for (final file in files) {
        try {
          if (await file.exists()) {
            total += await file.length();
          }
        } catch (_) {}
      }
      return total;
    } catch (e) {
      debugPrint('[AppUpdateService] Error calculating cache size: $e');
      return 0;
    }
  }

  /// Human-readable formatting of byte size (e.g. "16.4 MB", "512 KB", "0 B").
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  /// Clears all cached APK and Windows installer files and deletes empty cache folders.
  /// Returns the total number of bytes freed.
  static Future<int> clearInstallerCache() async {
    if (kIsWeb) return 0;
    int freedBytes = 0;
    try {
      final files = await getInstallerCacheFiles();
      for (final file in files) {
        try {
          if (await file.exists()) {
            final len = await file.length();
            await file.delete();
            freedBytes += len;
          }
        } catch (e) {
          debugPrint('[AppUpdateService] Failed to delete cache file ${file.path}: $e');
        }
      }

      // Cleanup empty update directories
      final updateDirs = await getInstallerCacheDirectories();
      for (final dir in updateDirs) {
        try {
          if (await dir.exists() && dir.listSync().isEmpty) {
            await dir.delete(recursive: true);
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[AppUpdateService] Error clearing installer cache: $e');
    }
    return freedBytes;
  }

  /// Automatically called during app startup (e.g. in SplashScreen).
  /// Checks whether an update was pending or completed, or cleans orphaned installers
  /// when the app is running on the latest version.
  static Future<void> autoClearInstallerCacheOnStartup() async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final pendingVersion = prefs.getString(_pendingUpdateVersionKey);

      String currentVersion = defaultFallbackVersion;
      try {
        final pkg = await PackageInfo.fromPlatform();
        if (pkg.version.trim().isNotEmpty) {
          currentVersion = pkg.version.trim();
        }
      } catch (_) {}

      bool shouldClean = false;

      if (pendingVersion != null && pendingVersion.isNotEmpty) {
        // If pendingVersion is no longer newer than currentVersion,
        // then the update has been installed successfully!
        final isPendingStillNewer = isRemoteNewer(
          remoteTag: pendingVersion,
          currentVersion: currentVersion,
        );
        if (!isPendingStillNewer) {
          debugPrint(
            '[AppUpdateService] Update to $currentVersion completed successfully. Cleaning installer cache.',
          );
          shouldClean = true;
          await prefs.remove(_pendingUpdateVersionKey);
        }
      } else {
        // If no pending flag is stored, but installer files exist in update directory:
        // Any installer currently in the cache from a previous session is obsolete once the app is open.
        final cacheSize = await getInstallerCacheSizeBytes();
        if (cacheSize > 0) {
          shouldClean = true;
        }
      }

      if (shouldClean) {
        final freed = await clearInstallerCache();
        if (freed > 0) {
          debugPrint(
            '[AppUpdateService] Auto-cleared installer cache on startup (${formatBytes(freed)} freed).',
          );
        }
      }
    } catch (e) {
      debugPrint('[AppUpdateService] Startup cache cleanup error: $e');
    }
  }
}
