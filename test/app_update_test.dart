import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/constants/api_constants.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/app_update_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/database_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/primary_host_server_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/storage_service.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    StorageService().resetForTest();
    await StorageService().init();
  });

  group('AppUpdateService version comparison & manifest parsing', () {
    test('compares semver and monotonic versionCode accurately', () {
      const installed = AppInstalledVersion(
        platform: 'android',
        versionName: '1.5.10',
        versionCode: 179628200,
      );

      const higherBuildSameSemver = AppReleaseInfo(
        platform: 'android',
        versionName: '1.5.10',
        versionCode: 179635600,
        fileName: 'ai-type-agent_1.5.10_android.apk',
        size: 1024,
        sha256: '',
        downloadUrl: 'https://example.com/a.apk',
        sourceType: 'primary_host',
        sourceLabel: 'App Chính',
      );
      expect(AppUpdateService.isCandidateNewer(installed, higherBuildSameSemver), isTrue);

      const sameBuild = AppReleaseInfo(
        platform: 'android',
        versionName: '1.5.10',
        versionCode: 179628200,
        fileName: 'ai-type-agent_1.5.10_android.apk',
        size: 1024,
        sha256: '',
        downloadUrl: 'https://example.com/a.apk',
        sourceType: 'primary_host',
        sourceLabel: 'App Chính',
      );
      expect(AppUpdateService.isCandidateNewer(installed, sameBuild), isFalse);

      const lowerBuild = AppReleaseInfo(
        platform: 'android',
        versionName: '1.5.10',
        versionCode: 179600000,
        fileName: 'ai-type-agent_1.5.10_android.apk',
        size: 1024,
        sha256: '',
        downloadUrl: 'https://example.com/a.apk',
        sourceType: 'primary_host',
        sourceLabel: 'App Chính',
      );
      expect(AppUpdateService.isCandidateNewer(installed, lowerBuild), isFalse);

      const higherSemver = AppReleaseInfo(
        platform: 'android',
        versionName: '1.6.0',
        versionCode: 1,
        fileName: 'ai-type-agent_1.6.0_android.apk',
        size: 1024,
        sha256: '',
        downloadUrl: 'https://example.com/a.apk',
        sourceType: 'github_release',
        sourceLabel: 'GitHub',
      );
      expect(AppUpdateService.isCandidateNewer(installed, higherSemver), isTrue);
    });

    test('parses multi-platform manifest for android, macos, ios, linux, windows', () {
      final fakeSha = 'a' * 64;
      final manifest = {
        'schema_version': 1,
        'platforms': {
          'android': {
            'version_name': '1.5.11',
            'version_code': 179636000,
            'file_name': 'ai-type-agent_1.5.11_android.apk',
            'size': 98000000,
            'sha256': fakeSha,
            'download_url': '/releases/ai-type-agent_1.5.11_android.apk',
          },
          'macos': {
            'version_name': '1.5.11',
            'version_code': 179636000,
            'file_name': 'ai-type-agent_1.5.11_macos.dmg',
            'size': 65000000,
            'sha256': fakeSha,
            'download_url': 'https://cdn.type.vn/ai-type-agent_1.5.11_macos.dmg',
          },
          'ios': {
            'version_name': '1.5.11',
            'version_code': 179636000,
            'file_name': 'ai-type-agent_1.5.11_ios.ipa',
            'size': 45000000,
            'sha256': fakeSha,
            'download_url': 'https://testflight.apple.com/join/example',
          },
        },
      };

      final android = AppUpdateService.parseManifestJson(
        manifest,
        platform: 'android',
        sourceType: 'custom_manifest',
        sourceLabel: 'CDN',
        baseUrl: 'https://cdn.type.vn',
      );
      expect(android, isNotNull);
      expect(android!.downloadUrl, 'https://cdn.type.vn/releases/ai-type-agent_1.5.11_android.apk');
      expect(android.versionCode, 179636000);
      expect(android.sha256, fakeSha);

      final macos = AppUpdateService.parseManifestJson(
        manifest,
        platform: 'macos',
        sourceType: 'custom_manifest',
        sourceLabel: 'CDN',
        baseUrl: 'https://cdn.type.vn',
      );
      expect(macos, isNotNull);
      expect(macos!.fileName, 'ai-type-agent_1.5.11_macos.dmg');

      final ios = AppUpdateService.parseManifestJson(
        manifest,
        platform: 'ios',
        sourceType: 'custom_manifest',
        sourceLabel: 'CDN',
      );
      expect(ios, isNotNull);
      expect(ios!.downloadUrl, 'https://testflight.apple.com/join/example');
    });

    test('parses GitHub Releases with latest_releases.json asset', () async {
      final expectedSha = 'b' * 64;
      final mockClient = MockClient((request) async {
        if (request.url.toString() == 'https://github.com/org/repo/releases/download/v1/latest_releases.json') {
          return http.Response(
            jsonEncode({
              'schema_version': 1,
              'platforms': {
                'android': {
                  'version_name': '1.5.12',
                  'version_code': 179699999,
                  'file_name': 'ai-type-agent_1.5.12_android.apk',
                  'size': 123456,
                  'sha256': expectedSha,
                },
              },
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final ghPayload = [
        {
          'tag_name': 'android-build-42',
          'name': 'Android build 42 (v1.5.12)',
          'draft': false,
          'published_at': '2026-12-04T04:00:00Z',
          'html_url': 'https://github.com/org/repo/releases/tag/android-build-42',
          'body': 'Release notes',
          'assets': [
            {
              'name': 'ai-type-agent_1.5.12_android.apk',
              'size': 123456,
              'browser_download_url': 'https://github.com/org/repo/releases/download/v1/ai-type-agent_1.5.12_android.apk',
            },
            {
              'name': 'latest_releases.json',
              'size': 300,
              'browser_download_url': 'https://github.com/org/repo/releases/download/v1/latest_releases.json',
            },
          ],
        },
      ];

      final rel = await AppUpdateService.parseGitHubReleasesPayload(
        ghPayload,
        platform: 'android',
        client: mockClient,
      );
      expect(rel, isNotNull);
      expect(rel!.versionName, '1.5.12');
      expect(rel.versionCode, 179699999);
      expect(rel.sha256, expectedSha);
      expect(rel.sourceType, 'github_release');
    });
  });

  group('PrimaryHostServerService OTA endpoints & Hybrid fallback E2E', () {
    late Directory tmpRoot;
    late DatabaseService db;
    late PrimaryHostServerService server;
    const token = 'test-ota-secret-token-12345';

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      tmpRoot = await Directory.systemTemp.createTemp('aitype_ota_e2e_');
      db = DatabaseService.forTest(p.join(tmpRoot.path, 'ota_test.db'));
      await db.init();
      server = PrimaryHostServerService.forTest(databaseService: db);
    });

    tearDown(() async {
      await server.stop();
      await db.close();
      if (tmpRoot.existsSync()) {
        await tmpRoot.delete(recursive: true);
      }
    });

    test('serves multi-platform manifest, Range download, SHA-256 verification and Hybrid fallback', () async {
      final releasesDir = Directory(p.join(tmpRoot.path, 'dist'))..createSync(recursive: true);
      final apkBytes = utf8.encode('PK\x03\x04FAKE_ANDROID_APK_PAYLOAD_2026_VERIFIED');
      final apkFile = File(p.join(releasesDir.path, 'ai-type-agent_1.5.10_android.apk'))
        ..writeAsBytesSync(apkBytes);
      final apkSha = sha256.convert(apkBytes).toString();

      final dmgBytes = utf8.encode('FAKE_MACOS_DMG_PAYLOAD');
      File(p.join(releasesDir.path, 'ai-type-agent_1.5.10_macos.dmg')).writeAsBytesSync(dmgBytes);
      final dmgSha = sha256.convert(dmgBytes).toString();

      File(p.join(releasesDir.path, 'latest_releases.json')).writeAsStringSync(
        jsonEncode({
          'schema_version': 1,
          'updated_at': '2026-12-04T04:00:00Z',
          'platforms': {
            'android': {
              'platform': 'android',
              'version_name': '1.5.10',
              'version_code': 179640000,
              'file_name': p.basename(apkFile.path),
              'size': apkBytes.length,
              'sha256': apkSha,
              'updated_at': '2026-12-04T04:00:00Z',
            },
            'macos': {
              'platform': 'macos',
              'version_name': '1.5.10',
              'version_code': 179640000,
              'file_name': 'ai-type-agent_1.5.10_macos.dmg',
              'size': dmgBytes.length,
              'sha256': dmgSha,
              'updated_at': '2026-12-04T04:00:00Z',
            },
          },
        }),
      );

      final started = await server.start(
        port: 0,
        token: token,
        deviceName: 'PC Build Test',
        releasesDir: releasesDir.path,
        bindAddress: InternetAddress.loopbackIPv4,
        enableDiscovery: false,
      );
      expect(started, isTrue);

      final baseUrl = 'http://127.0.0.1:${server.boundPort}';
      await StorageService().setSecretToken(token);

      // 1. Kiểm tra Hybrid ưu tiên App Chính khi App Chính có build cao hơn
      const olderInstalled = AppInstalledVersion(
        platform: 'android',
        versionName: '1.5.10',
        versionCode: 179620000,
      );
      final checkPrimary = await AppUpdateService.instance.checkForUpdate(
        sourceMode: AppUpdateSourceMode.hybrid,
        isSecondaryMode: true,
        gatewayUrl: baseUrl,
        onlineUrl: 'http://127.0.0.1:1/unreachable.json',
        installedOverride: olderInstalled,
      );
      expect(checkPrimary.hasUpdate, isTrue);
      expect(checkPrimary.latest, isNotNull);
      expect(checkPrimary.latest!.sourceType, 'primary_host');
      expect(checkPrimary.latest!.versionCode, 179640000);
      expect(checkPrimary.latest!.sha256, apkSha);
      expect(checkPrimary.checkedSources, ['App Chính (PC)']);

      // 2. Kiểm tra endpoint trả đúng metadata cho macOS
      final macRes = await http.get(
        Uri.parse('$baseUrl${ApiConstants.epRemoteAppUpdate}?platform=macos'),
        headers: {'Authorization': 'Bearer $token', 'X-Client-Id': 'mac_test_1'},
      );
      expect(macRes.statusCode, 200);
      final macJson = jsonDecode(macRes.body) as Map<String, dynamic>;
      expect(macJson['available'], isTrue);
      expect((macJson['available_platforms'] as List), containsAll(['android', 'macos']));
      expect((macJson['release'] as Map)['file_name'], 'ai-type-agent_1.5.10_macos.dmg');

      // 3. Kiểm tra HTTP Range download (206 Partial Content)
      final rangeRes = await http.get(
        Uri.parse('$baseUrl${ApiConstants.epRemoteAppUpdateDownload}?platform=android'),
        headers: {
          'Authorization': 'Bearer $token',
          'X-Client-Id': 'android_test_1',
          'Range': 'bytes=0-9',
        },
      );
      expect(rangeRes.statusCode, 206);
      expect(rangeRes.bodyBytes, apkBytes.sublist(0, 10));

      // 4. Tải đầy đủ qua AppUpdateService + xác thực SHA-256 thành công
      final dlDest = Directory(p.join(tmpRoot.path, 'dl_ok'))..createSync();
      final dlOk = await AppUpdateService.instance.downloadRelease(
        checkPrimary.latest!,
        destinationDirOverride: dlDest,
      );
      expect(dlOk.ok, isTrue);
      expect(dlOk.sha256, apkSha);
      expect(dlOk.filePath, isNotNull);
      expect(File(dlOk.filePath!).readAsBytesSync(), apkBytes);

      // 5. Nếu SHA-256 sai -> phải từ chối và xóa tệp .part ngay
      final tampered = AppReleaseInfo(
        platform: 'android',
        versionName: '1.5.10',
        versionCode: 179640000,
        fileName: 'tampered.apk',
        size: apkBytes.length,
        sha256: 'f' * 64,
        downloadUrl: checkPrimary.latest!.downloadUrl,
        sourceType: 'primary_host',
        sourceLabel: 'App Chính',
        requiresAuthHeaders: true,
      );
      final dlBad = await AppUpdateService.instance.downloadRelease(
        tampered,
        destinationDirOverride: dlDest,
      );
      expect(dlBad.ok, isFalse);
      expect(dlBad.error, contains('SHA-256'));
      expect(File(p.join(dlDest.path, 'app_updates', 'tampered.apk')).existsSync(), isFalse);
      expect(File(p.join(dlDest.path, 'app_updates', 'tampered.apk.part')).existsSync(), isFalse);

      // 6. Chế độ Hybrid tự fallback sang Online khi App Chính tắt / không kết nối được
      await server.stop();
      final onlineManifestUrl = 'https://releases.type.vn/latest_releases.json';
      final fallbackClient = MockClient((req) async {
        if (req.url.toString() == onlineManifestUrl) {
          return http.Response(
            jsonEncode({
              'schema_version': 1,
              'platforms': {
                'android': {
                  'version_name': '1.6.0',
                  'version_code': 179650000,
                  'file_name': 'ai-type-agent_1.6.0_android.apk',
                  'size': 90000000,
                  'sha256': apkSha,
                  'download_url': 'https://releases.type.vn/ai-type-agent_1.6.0_android.apk',
                },
              },
            }),
            200,
          );
        }
        return http.Response('down', 503);
      });

      final checkFallback = await AppUpdateService.instance.checkForUpdate(
        sourceMode: AppUpdateSourceMode.hybrid,
        isSecondaryMode: true,
        gatewayUrl: baseUrl,
        onlineUrl: onlineManifestUrl,
        installedOverride: olderInstalled,
        httpClient: fallbackClient,
      );
      expect(checkFallback.hasUpdate, isTrue);
      expect(checkFallback.latest, isNotNull);
      expect(checkFallback.latest!.sourceType, 'custom_manifest');
      expect(checkFallback.latest!.versionName, '1.6.0');
      expect(checkFallback.checkedSources.length, 2);
    });
  });
}
