import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../constants/api_constants.dart';
import 'storage_service.dart';

/// Nguồn kiểm tra bản cập nhật OTA đa nền tảng.
enum AppUpdateSourceMode {
  /// Ưu tiên kiểm tra từ App Chính (PC qua LAN/Tunnel), tự fallback sang Online (GitHub Releases / URL tùy chỉnh).
  hybrid,

  /// Chỉ kiểm tra và tải gói cập nhật từ máy tính App Chính.
  primaryHostOnly,

  /// Chỉ kiểm tra và tải từ nguồn Online (GitHub Releases hoặc JSON Manifest tùy chỉnh).
  onlineOnly,
}

class AppInstalledVersion {
  final String platform;
  final String versionName;
  final int versionCode;
  final String packageName;
  final int lastUpdateTimeMs;
  final String abi;
  final bool canRequestPackageInstalls;

  const AppInstalledVersion({
    required this.platform,
    required this.versionName,
    required this.versionCode,
    this.packageName = 'ai.type.agent.coder',
    this.lastUpdateTimeMs = 0,
    this.abi = '',
    this.canRequestPackageInstalls = true,
  });

  String get displayLabel =>
      versionCode > 1 ? 'v$versionName (build $versionCode)' : 'v$versionName';
}

class AppReleaseInfo {
  final String platform;
  final String versionName;
  final int versionCode;
  final String fileName;
  final int size;
  final String sha256;
  final String downloadUrl;
  final String sourceType; // 'primary_host' | 'github_release' | 'custom_manifest'
  final String sourceLabel;
  final String releaseNotes;
  final String publishedAt;
  final bool requiresAuthHeaders;
  final String releasePageUrl;

  const AppReleaseInfo({
    required this.platform,
    required this.versionName,
    required this.versionCode,
    required this.fileName,
    required this.size,
    required this.sha256,
    required this.downloadUrl,
    required this.sourceType,
    required this.sourceLabel,
    this.releaseNotes = '',
    this.publishedAt = '',
    this.requiresAuthHeaders = false,
    this.releasePageUrl = '',
  });

  String get signature => '$platform|$versionName|$versionCode|${sha256.toLowerCase()}';

  String get displayVersion =>
      versionCode > 0 ? 'v$versionName (build $versionCode)' : 'v$versionName';

  bool get isAndroidApk => platform == 'android' && fileName.toLowerCase().endsWith('.apk');
}

class AppUpdateCheckResult {
  final AppInstalledVersion installed;
  final AppReleaseInfo? latest;
  final bool hasUpdate;
  final List<String> checkedSources;
  final List<String> errors;
  final DateTime checkedAt;

  const AppUpdateCheckResult({
    required this.installed,
    required this.latest,
    required this.hasUpdate,
    required this.checkedSources,
    required this.errors,
    required this.checkedAt,
  });
}

class AppUpdateDownloadResult {
  final bool ok;
  final String? filePath;
  final String? sha256;
  final int bytesReceived;
  final bool cancelled;
  final String? error;

  const AppUpdateDownloadResult({
    required this.ok,
    this.filePath,
    this.sha256,
    this.bytesReceived = 0,
    this.cancelled = false,
    this.error,
  });
}

class AppUpdateInstallResult {
  final bool ok;
  final bool needsPermission;
  final String? message;
  final String? error;

  const AppUpdateInstallResult({
    required this.ok,
    this.needsPermission = false,
    this.message,
    this.error,
  });
}

class _DigestCollectorSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class AppUpdateService {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  static const MethodChannel _channel = MethodChannel('ai_type_agent/app_updater');

  static const String kFallbackVersionName = '1.5.12';
  static const int kFallbackBuildNumber = int.fromEnvironment('APP_BUILD_NUMBER', defaultValue: 1);

  /// Mặc định lấy từ GitHub Releases của dự án (có thể đổi sang JSON manifest riêng bất kỳ).
  static const String defaultOnlineReleasesUrl =
      'https://api.github.com/repos/bienso629/ai.type.agent/releases';

  static String serializeSourceMode(AppUpdateSourceMode mode) {
    switch (mode) {
      case AppUpdateSourceMode.primaryHostOnly:
        return 'primary_host';
      case AppUpdateSourceMode.onlineOnly:
        return 'online';
      case AppUpdateSourceMode.hybrid:
        return 'hybrid';
    }
  }

  static AppUpdateSourceMode parseSourceMode(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'primary_host':
        return AppUpdateSourceMode.primaryHostOnly;
      case 'online':
        return AppUpdateSourceMode.onlineOnly;
      default:
        return AppUpdateSourceMode.hybrid;
    }
  }

  static String sourceModeLabel(AppUpdateSourceMode mode) {
    switch (mode) {
      case AppUpdateSourceMode.hybrid:
        return 'Kết hợp (App Chính -> Online)';
      case AppUpdateSourceMode.primaryHostOnly:
        return 'Chỉ App Chính (PC)';
      case AppUpdateSourceMode.onlineOnly:
        return 'Chỉ Online (GitHub / Server)';
    }
  }

  static String currentPlatformKey() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isIOS) return 'ios';
    if (Platform.isLinux) return 'linux';
    if (Platform.isWindows) return 'windows';
    return Platform.operatingSystem.toLowerCase();
  }

  static String platformDisplayLabel(String platform) {
    switch (platform.trim().toLowerCase()) {
      case 'android':
        return 'Android (.apk)';
      case 'macos':
        return 'macOS (.dmg / .zip)';
      case 'ios':
        return 'iOS (.ipa / TestFlight)';
      case 'linux':
        return 'Linux (.deb / .tar.gz)';
      case 'windows':
        return 'Windows (.exe / .msi)';
      default:
        return platform.toUpperCase();
    }
  }

  /// So sánh hai chuỗi semver (ví dụ `1.5.11` vs `1.5.10`). Trả về >0 nếu a > b, <0 nếu a < b, 0 nếu bằng nhau.
  static int compareSemver(String a, String b) {
    List<int> parse(String raw) {
      final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.split('-').first;
      final parts = clean.split('.');
      return [
        for (var i = 0; i < 3; i++)
          i < parts.length ? (int.tryParse(parts[i].replaceAll(RegExp(r'[^0-9]'), '')) ?? 0) : 0,
      ];
    }

    final pa = parse(a);
    final pb = parse(b);
    for (var i = 0; i < 3; i++) {
      if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
    }
    return 0;
  }

  /// So sánh độ mới giữa hai ứng viên phát hành (trả >0 nếu a mới hơn b).
  static int compareCandidates(AppReleaseInfo a, AppReleaseInfo b) {
    final semverCmp = compareSemver(a.versionName, b.versionName);
    if (semverCmp != 0) return semverCmp;
    if (a.versionCode != b.versionCode) {
      return a.versionCode.compareTo(b.versionCode);
    }
    final ta = DateTime.tryParse(a.publishedAt)?.millisecondsSinceEpoch ?? 0;
    final tb = DateTime.tryParse(b.publishedAt)?.millisecondsSinceEpoch ?? 0;
    return ta.compareTo(tb);
  }

  /// Xác định `candidate` có thực sự mới hơn phiên bản `installed` đang chạy hay không (chống downgrade/lặp vô hạn).
  static bool isCandidateNewer(AppInstalledVersion installed, AppReleaseInfo candidate) {
    if (candidate.downloadUrl.trim().isEmpty) return false;
    final semverCmp = compareSemver(candidate.versionName, installed.versionName);
    if (semverCmp > 0) return true;
    if (semverCmp < 0) return false;
    if (candidate.versionCode > 0 && installed.versionCode > 0) {
      return candidate.versionCode > installed.versionCode;
    }
    if (candidate.versionCode > 0 && installed.versionCode <= 0) {
      return true;
    }
    if (candidate.publishedAt.isNotEmpty && installed.lastUpdateTimeMs > 0) {
      final pubMs = DateTime.tryParse(candidate.publishedAt)?.millisecondsSinceEpoch ?? 0;
      // Chỉ coi là mới hơn khi bản build mới hơn thời điểm cài đặt ít nhất 60 giây
      return pubMs > installed.lastUpdateTimeMs + 60 * 1000;
    }
    return false;
  }

  static bool matchesPlatformAsset(String fileName, String platform) {
    final lower = fileName.trim().toLowerCase();
    if (lower.isEmpty || lower.endsWith('.sha256') || lower.endsWith('.json') || lower.endsWith('.part')) {
      return false;
    }
    switch (platform.trim().toLowerCase()) {
      case 'android':
        return lower.endsWith('.apk');
      case 'macos':
        return lower.endsWith('.dmg') ||
            lower.endsWith('.pkg') ||
            (lower.endsWith('.zip') && (lower.contains('macos') || lower.contains('darwin')));
      case 'ios':
        return lower.endsWith('.ipa');
      case 'linux':
        return lower.endsWith('.deb') ||
            lower.endsWith('.appimage') ||
            (lower.endsWith('.tar.gz') && lower.contains('linux'));
      case 'windows':
        return lower.endsWith('.exe') ||
            lower.endsWith('.msi') ||
            (lower.endsWith('.zip') && lower.contains('windows'));
      default:
        return false;
    }
  }

  static int _parseInt(dynamic raw) {
    if (raw is int) return raw > 0 ? raw : 0;
    if (raw is num) return raw > 0 ? raw.toInt() : 0;
    final parsed = int.tryParse(raw?.toString().trim() ?? '');
    return (parsed != null && parsed > 0) ? parsed : 0;
  }

  static String _extractVersionFromText(String text, {String fallback = kFallbackVersionName}) {
    final m = RegExp(r'(?:^|[^0-9])v?(\d+\.\d+\.\d+)(?:[^0-9]|$)').firstMatch(text);
    return m?.group(1) ?? fallback;
  }

  static int _extractVersionCodeFromText(String text) {
    final m = RegExp(r'versionCode\s*[:=\s]\s*(\d+)', caseSensitive: false).firstMatch(text);
    if (m != null) {
      return int.tryParse(m.group(1) ?? '') ?? 0;
    }
    final m2 = RegExp(r'build[_\-\s]*number\s*[:=\s]\s*(\d+)', caseSensitive: false).firstMatch(text);
    if (m2 != null) {
      return int.tryParse(m2.group(1) ?? '') ?? 0;
    }
    return 0;
  }

  static String _resolveDownloadUrl(String rawUrl, String? baseUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final cleanBase = (baseUrl ?? '').trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanBase.isEmpty) return trimmed;
    if (trimmed.startsWith('/')) {
      return '$cleanBase$trimmed';
    }
    return '$cleanBase/$trimmed';
  }

  /// Phân tích JSON manifest đa nền tảng (`platforms.<os>` hoặc phản hồi `/api/remote/app_update`).
  static AppReleaseInfo? parseManifestJson(
    dynamic decoded, {
    required String platform,
    required String sourceType,
    required String sourceLabel,
    String? baseUrl,
    bool requiresAuthHeaders = false,
  }) {
    if (decoded is! Map) return null;
    final normPlat = platform.trim().toLowerCase();

    Map<String, dynamic>? entry;
    if (decoded['release'] is Map) {
      entry = Map<String, dynamic>.from(decoded['release'] as Map);
    } else if (decoded['platforms'] is Map) {
      final platforms = decoded['platforms'] as Map;
      if (platforms[normPlat] is Map) {
        entry = Map<String, dynamic>.from(platforms[normPlat] as Map);
      }
    } else {
      final declaredPlat = (decoded['platform']?.toString() ?? '').trim().toLowerCase();
      if (declaredPlat.isEmpty || declaredPlat == normPlat) {
        entry = Map<String, dynamic>.from(decoded);
      }
    }

    if (entry == null) return null;

    final fileName = (entry['file_name'] ?? entry['fileName'] ?? '').toString().trim();
    final rawDownload = (entry['download_url'] ??
            entry['downloadUrl'] ??
            entry['download_path'] ??
            entry['downloadPath'] ??
            entry['url'] ??
            '')
        .toString()
        .trim();
    final downloadUrl = _resolveDownloadUrl(rawDownload, baseUrl);
    if (downloadUrl.isEmpty) return null;

    final effectiveFileName = fileName.isNotEmpty
        ? fileName
        : p.basename(Uri.tryParse(downloadUrl)?.path ?? 'ai-type-agent_update');

    final versionNameRaw = (entry['version_name'] ?? entry['versionName'] ?? entry['version'] ?? '').toString().trim();
    final versionName = versionNameRaw.isNotEmpty
        ? versionNameRaw.replaceFirst(RegExp(r'^[vV]'), '')
        : _extractVersionFromText(effectiveFileName);

    final versionCode = _parseInt(entry['version_code'] ?? entry['versionCode'] ?? entry['build_number']);
    final size = _parseInt(entry['size']);
    final shaHex = (entry['sha256']?.toString() ?? '').trim().toLowerCase();
    final updatedAt = (entry['updated_at'] ?? entry['updatedAt'] ?? entry['published_at'] ?? decoded['updated_at'] ?? '')
        .toString()
        .trim();
    final releaseNotes = (entry['release_notes'] ?? entry['releaseNotes'] ?? entry['notes'] ?? '').toString().trim();
    final releasePageUrl = (entry['release_page_url'] ?? entry['html_url'] ?? '').toString().trim();

    return AppReleaseInfo(
      platform: normPlat,
      versionName: versionName,
      versionCode: versionCode,
      fileName: effectiveFileName,
      size: size,
      sha256: RegExp(r'^[a-f0-9]{64}$').hasMatch(shaHex) ? shaHex : '',
      downloadUrl: downloadUrl,
      sourceType: sourceType,
      sourceLabel: sourceLabel,
      releaseNotes: releaseNotes,
      publishedAt: updatedAt,
      requiresAuthHeaders: requiresAuthHeaders,
      releasePageUrl: releasePageUrl,
    );
  }

  /// Phân tích danh sách/đối tượng GitHub Releases API, tự đọc kèm `latest_releases.json` và `.sha256` nếu có.
  static Future<AppReleaseInfo?> parseGitHubReleasesPayload(
    dynamic decoded, {
    required String platform,
    http.Client? client,
  }) async {
    final normPlat = platform.trim().toLowerCase();
    final releases = <Map<String, dynamic>>[];
    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) releases.add(Map<String, dynamic>.from(item));
      }
    } else if (decoded is Map) {
      releases.add(Map<String, dynamic>.from(decoded));
    }

    for (final rel in releases) {
      if (rel['draft'] == true) continue;
      final assetsRaw = rel['assets'];
      if (assetsRaw is! List || assetsRaw.isEmpty) continue;
      final assets = assetsRaw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

      Map<String, dynamic>? binaryAsset;
      Map<String, dynamic>? manifestAsset;
      for (final a in assets) {
        final name = (a['name']?.toString() ?? '').trim();
        if (name.toLowerCase() == 'latest_releases.json') {
          manifestAsset = a;
        }
        if (binaryAsset == null && matchesPlatformAsset(name, normPlat)) {
          binaryAsset = a;
        }
      }

      if (binaryAsset == null) continue;

      final binaryName = (binaryAsset['name']?.toString() ?? '').trim();
      final binaryDownloadUrl = (binaryAsset['browser_download_url']?.toString() ?? '').trim();
      if (binaryDownloadUrl.isEmpty) continue;

      final binarySize = _parseInt(binaryAsset['size']);
      final tagName = (rel['tag_name']?.toString() ?? '').trim();
      final relName = (rel['name']?.toString() ?? '').trim();
      final body = (rel['body']?.toString() ?? '').trim();
      final publishedAt = (rel['published_at']?.toString() ?? '').trim();
      final htmlUrl = (rel['html_url']?.toString() ?? '').trim();

      String versionName = _extractVersionFromText('$relName $binaryName $tagName');
      int versionCode = _extractVersionCodeFromText('$body\n$relName');
      String sha256Hex = '';
      String releaseNotes = body;

      // 1. Nếu release có đính kèm latest_releases.json -> tải đọc metadata chính xác (versionCode + sha256)
      if (manifestAsset != null && client != null) {
        final manifestUrl = (manifestAsset['browser_download_url']?.toString() ?? '').trim();
        if (manifestUrl.isNotEmpty) {
          try {
            final r = await client
                .get(Uri.parse(manifestUrl), headers: const {'Accept': 'application/json'})
                .timeout(const Duration(seconds: 8));
            if (r.statusCode == 200) {
              final mJson = jsonDecode(utf8.decode(r.bodyBytes));
              if (mJson is Map) {
                Map<String, dynamic>? platEntry;
                if (mJson['platforms'] is Map && (mJson['platforms'] as Map)[normPlat] is Map) {
                  platEntry = Map<String, dynamic>.from((mJson['platforms'] as Map)[normPlat] as Map);
                }
                if (platEntry != null) {
                  final vn = (platEntry['version_name']?.toString() ?? '').trim();
                  if (vn.isNotEmpty) versionName = vn;
                  final vc = _parseInt(platEntry['version_code']);
                  if (vc > 0) versionCode = vc;
                  final sh = (platEntry['sha256']?.toString() ?? '').trim().toLowerCase();
                  if (RegExp(r'^[a-f0-9]{64}$').hasMatch(sh)) sha256Hex = sh;
                  final notes = (platEntry['release_notes']?.toString() ?? '').trim();
                  if (notes.isNotEmpty) releaseNotes = notes;
                }
              }
            }
          } catch (_) {}
        }
      }

      // 2. Nếu chưa có sha256 -> thử đọc tệp sidecar `<binaryName>.sha256`
      if (sha256Hex.isEmpty && client != null) {
        final shaAsset = assets.cast<Map<String, dynamic>?>().firstWhere(
              (a) => (a?['name']?.toString() ?? '').trim().toLowerCase() == '${binaryName.toLowerCase()}.sha256',
              orElse: () => null,
            );
        final shaUrl = (shaAsset?['browser_download_url']?.toString() ?? '').trim();
        if (shaUrl.isNotEmpty) {
          try {
            final r = await client.get(Uri.parse(shaUrl)).timeout(const Duration(seconds: 6));
            if (r.statusCode == 200) {
              final firstToken = utf8.decode(r.bodyBytes).trim().split(RegExp(r'\s+')).first.trim().toLowerCase();
              if (RegExp(r'^[a-f0-9]{64}$').hasMatch(firstToken)) {
                sha256Hex = firstToken;
              }
            }
          } catch (_) {}
        }
      }

      return AppReleaseInfo(
        platform: normPlat,
        versionName: versionName,
        versionCode: versionCode,
        fileName: binaryName,
        size: binarySize,
        sha256: sha256Hex,
        downloadUrl: binaryDownloadUrl,
        sourceType: 'github_release',
        sourceLabel: 'GitHub Releases${tagName.isNotEmpty ? ' ($tagName)' : ''}',
        releaseNotes: releaseNotes,
        publishedAt: publishedAt,
        requiresAuthHeaders: false,
        releasePageUrl: htmlUrl,
      );
    }

    return null;
  }

  /// Lấy thông tin phiên bản thực tế đang cài đặt trên thiết bị.
  Future<AppInstalledVersion> getInstalledVersion() async {
    final plat = currentPlatformKey();
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>('getInstalledVersion');
        if (raw != null) {
          return AppInstalledVersion(
            platform: 'android',
            versionName: (raw['versionName']?.toString().trim().isNotEmpty == true)
                ? raw['versionName'].toString().trim()
                : kFallbackVersionName,
            versionCode: _parseInt(raw['versionCode']),
            packageName: raw['packageName']?.toString() ?? 'ai.type.agent.coder',
            lastUpdateTimeMs: _parseInt(raw['lastUpdateTimeMs']),
            abi: raw['abi']?.toString() ?? '',
            canRequestPackageInstalls: raw['canRequestPackageInstalls'] == true,
          );
        }
      } catch (_) {}
    }
    return AppInstalledVersion(
      platform: plat,
      versionName: kFallbackVersionName,
      versionCode: kFallbackBuildNumber,
      canRequestPackageInstalls: true,
    );
  }

  Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>('canRequestPackageInstalls')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openUnknownSourcesSettings() async {
    if (!Platform.isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>('openUnknownSourcesSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<int> cleanupCachedUpdates({String? keepFilePath}) async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>(
          'cleanupCachedApks',
          {'keepFilePath': keepFilePath ?? ''},
        );
        return _parseInt(raw?['deleted']);
      } catch (_) {}
    }
    var deleted = 0;
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory(p.join(tmp.path, 'app_updates'));
      if (dir.existsSync()) {
        final keepNorm = (keepFilePath ?? '').trim().isNotEmpty ? p.normalize(p.absolute(keepFilePath!)) : '';
        for (final entity in dir.listSync(followLinks: false)) {
          if (entity is File) {
            final norm = p.normalize(p.absolute(entity.path));
            if (keepNorm.isEmpty || norm != keepNorm) {
              try {
                entity.deleteSync();
                deleted++;
              } catch (_) {}
            }
          }
        }
      }
    } catch (_) {}
    return deleted;
  }

  Future<Map<String, String>> _buildPrimaryAuthHeaders() async {
    final storage = StorageService();
    final token = await storage.getSecretToken();
    final clientId = await storage.getClientDeviceId();
    final clientName = await storage.getClientDeviceName();
    final headers = <String, String>{
      'Accept': 'application/json',
      'X-Client-Id': clientId,
      'X-Client-Name': Uri.encodeComponent(clientName),
      'X-Client-OS': Platform.operatingSystem,
    };
    if (token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
      headers['X-Secret-Token'] = token;
    }
    return headers;
  }

  Future<({AppReleaseInfo? release, String? error})> _fetchFromPrimaryHost({
    required String gatewayUrl,
    required String platform,
    required http.Client client,
  }) async {
    final cleanBase = gatewayUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanBase.isEmpty) {
      return (release: null, error: 'Chưa cấu hình địa chỉ máy tính App Chính.');
    }
    try {
      final uri = Uri.parse('$cleanBase${ApiConstants.epRemoteAppUpdate}?platform=${Uri.encodeQueryComponent(platform)}');
      final res = await client
          .get(uri, headers: await _buildPrimaryAuthHeaders())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        if (decoded is Map && decoded['available'] == true) {
          final hostName = (decoded['host_name']?.toString().trim().isNotEmpty == true)
              ? decoded['host_name'].toString().trim()
              : 'App Chính';
          final parsed = parseManifestJson(
            decoded,
            platform: platform,
            sourceType: 'primary_host',
            sourceLabel: 'App Chính ($hostName)',
            baseUrl: cleanBase,
            requiresAuthHeaders: true,
          );
          return (release: parsed, error: null);
        }
        return (release: null, error: null);
      }
      if (res.statusCode == 404) {
        return (
          release: null,
          error: 'App Chính chưa hỗ trợ API cập nhật OTA (hãy nâng cấp App Chính lên bản mới nhất).',
        );
      }
      return (release: null, error: 'App Chính phản hồi HTTP ${res.statusCode}.');
    } catch (e) {
      return (release: null, error: 'Không liên lạc được App Chính: $e');
    }
  }

  Future<({AppReleaseInfo? release, String? error})> _fetchFromOnlineSource({
    required String onlineUrl,
    required String platform,
    required http.Client client,
  }) async {
    final targetUrl = onlineUrl.trim().isNotEmpty ? onlineUrl.trim() : defaultOnlineReleasesUrl;
    try {
      final uri = Uri.parse(targetUrl);
      final isGitHubApi = uri.host.toLowerCase() == 'api.github.com' && uri.path.contains('/releases');
      final effectiveUri = (isGitHubApi && !uri.queryParameters.containsKey('per_page'))
          ? uri.replace(queryParameters: {...uri.queryParameters, 'per_page': '10'})
          : uri;

      final res = await client
          .get(
            effectiveUri,
            headers: const {
              'Accept': 'application/vnd.github+json, application/json',
              'User-Agent': 'AI-Type-Agent-Updater/$kFallbackVersionName',
            },
          )
          .timeout(const Duration(seconds: 12));

      if (res.statusCode != 200) {
        return (release: null, error: 'Nguồn Online phản hồi HTTP ${res.statusCode}.');
      }

      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (isGitHubApi ||
          (decoded is List && decoded.isNotEmpty && decoded.first is Map && (decoded.first as Map).containsKey('assets')) ||
          (decoded is Map && decoded.containsKey('assets') && decoded.containsKey('tag_name'))) {
        final rel = await parseGitHubReleasesPayload(decoded, platform: platform, client: client);
        return (release: rel, error: null);
      }

      final baseUrl = uri.hasScheme ? '${uri.scheme}://${uri.authority}' : '';
      final parsed = parseManifestJson(
        decoded,
        platform: platform,
        sourceType: 'custom_manifest',
        sourceLabel: 'Online (${uri.host.isNotEmpty ? uri.host : 'Manifest'})',
        baseUrl: baseUrl,
        requiresAuthHeaders: false,
      );
      return (release: parsed, error: null);
    } catch (e) {
      return (release: null, error: 'Không thể kiểm tra nguồn Online: $e');
    }
  }

  /// Kiểm tra bản cập nhật theo cơ chế Hybrid (ưu tiên App Chính PC, tự fallback sang Online / GitHub Releases).
  Future<AppUpdateCheckResult> checkForUpdate({
    required AppUpdateSourceMode sourceMode,
    required bool isSecondaryMode,
    required String gatewayUrl,
    String onlineUrl = '',
    AppInstalledVersion? installedOverride,
    http.Client? httpClient,
  }) async {
    final installed = installedOverride ?? await getInstalledVersion();
    final platform = installed.platform;
    final ownClient = httpClient == null;
    final client = httpClient ?? http.Client();

    final checkedSources = <String>[];
    final errors = <String>[];
    final candidates = <AppReleaseInfo>[];

    try {
      final canTryPrimary = (sourceMode == AppUpdateSourceMode.hybrid ||
              sourceMode == AppUpdateSourceMode.primaryHostOnly) &&
          isSecondaryMode &&
          gatewayUrl.trim().isNotEmpty;

      AppReleaseInfo? primaryRelease;
      if (canTryPrimary) {
        checkedSources.add('App Chính (PC)');
        final primaryRes = await _fetchFromPrimaryHost(
          gatewayUrl: gatewayUrl,
          platform: platform,
          client: client,
        );
        if (primaryRes.error != null) {
          errors.add(primaryRes.error!);
        }
        primaryRelease = primaryRes.release;
        if (primaryRelease != null) {
          candidates.add(primaryRelease);
        }
      } else if (sourceMode == AppUpdateSourceMode.primaryHostOnly) {
        errors.add('Chế độ Chỉ App Chính yêu cầu thiết bị đang kết nối App Phụ tới máy tính App Chính.');
      }

      final primaryAlreadyHasUpdate =
          primaryRelease != null && isCandidateNewer(installed, primaryRelease);

      // Trong chế độ Hybrid: nếu App Chính đã có bản mới hơn -> ưu tiên dùng luôn (tải LAN/Tunnel siêu nhanh);
      // nếu App Chính tắt / chưa có bản mới -> tự fallback sang nguồn Online.
      final shouldTryOnline = sourceMode == AppUpdateSourceMode.onlineOnly ||
          (sourceMode == AppUpdateSourceMode.hybrid && !primaryAlreadyHasUpdate);

      if (shouldTryOnline) {
        final label = onlineUrl.trim().isNotEmpty ? 'Online (URL tùy chỉnh)' : 'Online (GitHub Releases)';
        checkedSources.add(label);
        final onlineRes = await _fetchFromOnlineSource(
          onlineUrl: onlineUrl,
          platform: platform,
          client: client,
        );
        if (onlineRes.error != null) {
          errors.add(onlineRes.error!);
        }
        if (onlineRes.release != null) {
          candidates.add(onlineRes.release!);
        }
      }

      AppReleaseInfo? best;
      for (final c in candidates) {
        if (best == null || compareCandidates(c, best) > 0) {
          best = c;
        }
      }

      final hasUpdate = best != null && isCandidateNewer(installed, best);
      return AppUpdateCheckResult(
        installed: installed,
        latest: best,
        hasUpdate: hasUpdate,
        checkedSources: checkedSources,
        errors: errors,
        checkedAt: DateTime.now(),
      );
    } finally {
      if (ownClient) client.close();
    }
  }

  static String _sanitizeFileName(String raw, String fallbackExt) {
    final base = p.basename(raw.trim());
    if (base.isEmpty || base == '.' || base == '..') {
      return 'ai-type-agent-update$fallbackExt';
    }
    return base.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  }

  /// Tải gói cập nhật về thư mục cache riêng (`app_updates/`) theo luồng stream + đối chiếu SHA-256 tức thì.
  Future<AppUpdateDownloadResult> downloadRelease(
    AppReleaseInfo release, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
    http.Client? httpClient,
    Directory? destinationDirOverride,
  }) async {
    final ownClient = httpClient == null;
    final client = httpClient ?? http.Client();
    File? partFile;

    try {
      final baseDir = destinationDirOverride ?? await getTemporaryDirectory();
      final updatesDir = Directory(p.join(baseDir.path, 'app_updates'));
      if (!updatesDir.existsSync()) {
        updatesDir.createSync(recursive: true);
      }

      final fallbackExt = release.platform == 'android' ? '.apk' : '.bin';
      final safeName = _sanitizeFileName(release.fileName, fallbackExt);
      final finalPath = p.join(updatesDir.path, safeName);
      partFile = File('$finalPath.part');
      if (partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }

      final req = http.Request('GET', Uri.parse(release.downloadUrl));
      req.headers['User-Agent'] = 'AI-Type-Agent-Updater/$kFallbackVersionName';
      if (release.requiresAuthHeaders) {
        final authHeaders = await _buildPrimaryAuthHeaders();
        req.headers.addAll(authHeaders);
      }

      final streamed = await client.send(req).timeout(const Duration(seconds: 30));
      if (streamed.statusCode != 200) {
        return AppUpdateDownloadResult(
          ok: false,
          error: 'Máy chủ trả về HTTP ${streamed.statusCode} khi tải gói cập nhật.',
        );
      }

      final totalBytes = (streamed.contentLength != null && streamed.contentLength! > 0)
          ? streamed.contentLength!
          : release.size;
      final sink = partFile.openWrite();
      final digestCollector = _DigestCollectorSink();
      final shaInput = sha256.startChunkedConversion(digestCollector);

      var received = 0;
      var cancelled = false;
      try {
        await for (final chunk in streamed.stream) {
          if (isCancelled?.call() == true) {
            cancelled = true;
            break;
          }
          sink.add(chunk);
          shaInput.add(chunk);
          received += chunk.length;
          onProgress?.call(received, totalBytes);
        }
        await sink.flush();
      } finally {
        await sink.close();
        shaInput.close();
      }

      if (cancelled) {
        try {
          if (partFile.existsSync()) partFile.deleteSync();
        } catch (_) {}
        return AppUpdateDownloadResult(
          ok: false,
          bytesReceived: received,
          cancelled: true,
          error: 'Đã hủy tải gói cập nhật.',
        );
      }

      if (received <= 0) {
        try {
          if (partFile.existsSync()) partFile.deleteSync();
        } catch (_) {}
        return const AppUpdateDownloadResult(
          ok: false,
          error: 'Tệp tải về rỗng (0 byte).',
        );
      }

      final actualSha = digestCollector.value?.toString().toLowerCase() ?? '';
      final expectedSha = release.sha256.trim().toLowerCase();
      if (expectedSha.isNotEmpty && actualSha != expectedSha) {
        try {
          if (partFile.existsSync()) partFile.deleteSync();
        } catch (_) {}
        return AppUpdateDownloadResult(
          ok: false,
          bytesReceived: received,
          sha256: actualSha,
          error: 'Mã kiểm tra SHA-256 không khớp (tệp có thể bị lỗi khi truyền tải). Hãy thử tải lại.',
        );
      }

      final finalFile = File(finalPath);
      if (finalFile.existsSync()) {
        try {
          finalFile.deleteSync();
        } catch (_) {}
      }
      await partFile.rename(finalPath);
      partFile = null;

      return AppUpdateDownloadResult(
        ok: true,
        filePath: finalPath,
        sha256: actualSha,
        bytesReceived: received,
      );
    } catch (e) {
      if (partFile != null && partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }
      return AppUpdateDownloadResult(
        ok: false,
        error: 'Lỗi tải gói cập nhật: $e',
      );
    } finally {
      if (ownClient) client.close();
    }
  }

  /// Kích hoạt trình cài đặt bản cập nhật phù hợp theo nền tảng (Android mở PackageInstaller 1 chạm; Desktop mở tệp/thư mục).
  Future<AppUpdateInstallResult> installDownloadedRelease({
    required String filePath,
    required AppReleaseInfo release,
  }) async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>(
          'installApk',
          {'filePath': filePath},
        );
        if (raw == null) {
          return const AppUpdateInstallResult(ok: false, error: 'Không nhận được phản hồi từ trình cài đặt Android.');
        }
        if (raw['ok'] == true) {
          return const AppUpdateInstallResult(
            ok: true,
            message: 'Đã mở trình cài đặt Android. Hãy bấm "Cập nhật" để hoàn tất.',
          );
        }
        return AppUpdateInstallResult(
          ok: false,
          needsPermission: raw['needsPermission'] == true,
          error: raw['error']?.toString() ?? 'Không thể mở trình cài đặt APK.',
        );
      } catch (e) {
        return AppUpdateInstallResult(ok: false, error: 'Lỗi gọi trình cài đặt Android: $e');
      }
    }

    if (Platform.isIOS) {
      final url = release.releasePageUrl.isNotEmpty ? release.releasePageUrl : release.downloadUrl;
      final uri = Uri.tryParse(url);
      if (uri != null && await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return const AppUpdateInstallResult(
          ok: true,
          message: 'Đã mở trang phát hành / TestFlight cho iOS.',
        );
      }
      return const AppUpdateInstallResult(
        ok: false,
        error: 'Trên iOS hãy cập nhật ứng dụng qua TestFlight hoặc App Store.',
      );
    }

    // macOS / Linux / Windows: mở trực tiếp tệp cài đặt (hoặc thư mục chứa tệp)
    try {
      final f = File(filePath);
      if (!f.existsSync()) {
        return const AppUpdateInstallResult(ok: false, error: 'Không tìm thấy gói cài đặt vừa tải.');
      }
      if (Platform.isMacOS) {
        await Process.start('open', [f.path], mode: ProcessStartMode.detached);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [f.parent.path], mode: ProcessStartMode.detached);
      } else if (Platform.isWindows) {
        await Process.start('explorer', ['/select,', f.path], mode: ProcessStartMode.detached);
      }
      return AppUpdateInstallResult(
        ok: true,
        message: 'Đã mở gói cập nhật tại ${f.path}.',
      );
    } catch (e) {
      return AppUpdateInstallResult(ok: false, error: 'Không mở được gói cài đặt: $e');
    }
  }
}
