import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/services/app_update_service.dart';
import '../core/services/remote_file_download_service.dart';
import '../core/services/storage_service.dart';

enum AppUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  needsPermission,
  installing,
  error,
}

class AppUpdateProvider extends ChangeNotifier {
  final StorageService _storage = StorageService();
  final AppUpdateService _service = AppUpdateService.instance;

  AppInstalledVersion _installed = AppInstalledVersion(
    platform: AppUpdateService.currentPlatformKey(),
    versionName: AppUpdateService.kFallbackVersionName,
    versionCode: AppUpdateService.kFallbackBuildNumber,
  );
  AppReleaseInfo? _availableRelease;
  AppUpdatePhase _phase = AppUpdatePhase.idle;
  bool _autoCheckEnabled = true;
  AppUpdateSourceMode _sourceMode = AppUpdateSourceMode.hybrid;
  String _onlineUrl = '';
  String _dismissedSignature = '';
  List<String> _checkedSources = const [];
  List<String> _lastErrors = const [];
  DateTime? _lastCheckedAt;
  String _statusMessage = '';
  String _errorMessage = '';

  String? _downloadedFilePath;
  String? _downloadedSignature;
  String? _downloadedSha256;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  bool _downloadCancelRequested = false;
  bool _resumeInstallAfterPermission = false;
  bool _didAutoCheckThisSession = false;
  bool _initialized = false;
  bool _disposed = false;

  AppInstalledVersion get installed => _installed;
  AppReleaseInfo? get availableRelease => _availableRelease;
  AppUpdatePhase get phase => _phase;
  bool get autoCheckEnabled => _autoCheckEnabled;
  AppUpdateSourceMode get sourceMode => _sourceMode;
  String get onlineUrl => _onlineUrl;
  List<String> get checkedSources => _checkedSources;
  List<String> get lastErrors => _lastErrors;
  DateTime? get lastCheckedAt => _lastCheckedAt;
  String get statusMessage => _statusMessage;
  String get errorMessage => _errorMessage;
  String? get downloadedFilePath => _downloadedFilePath;
  String? get downloadedSha256 => _downloadedSha256;
  int get receivedBytes => _receivedBytes;
  int get totalBytes => _totalBytes;

  bool get isChecking => _phase == AppUpdatePhase.checking;
  bool get isDownloading => _phase == AppUpdatePhase.downloading;
  bool get hasUpdate =>
      _availableRelease != null && AppUpdateService.isCandidateNewer(_installed, _availableRelease!);

  bool get hasReadyDownloadedFile =>
      _availableRelease != null &&
      _downloadedFilePath != null &&
      _downloadedSignature == _availableRelease!.signature &&
      File(_downloadedFilePath!).existsSync();

  double? get downloadProgress {
    if (_totalBytes <= 0) return null;
    return (_receivedBytes / _totalBytes).clamp(0.0, 1.0);
  }

  String get downloadProgressLabel {
    if (_totalBytes > 0) {
      final pct = ((_receivedBytes / _totalBytes) * 100).clamp(0, 100).toStringAsFixed(0);
      return '$pct% (${RemoteFileDownloadService.formatBytes(_receivedBytes)} / ${RemoteFileDownloadService.formatBytes(_totalBytes)})';
    }
    return RemoteFileDownloadService.formatBytes(_receivedBytes);
  }

  bool get shouldShowBanner {
    if (_availableRelease == null) return false;
    if (_phase == AppUpdatePhase.downloading ||
        _phase == AppUpdatePhase.readyToInstall ||
        _phase == AppUpdatePhase.needsPermission ||
        _phase == AppUpdatePhase.installing) {
      return true;
    }
    if (!hasUpdate) return false;
    return _dismissedSignature != _availableRelease!.signature;
  }

  AppUpdateProvider() {
    unawaited(init());
  }

  @override
  void dispose() {
    _disposed = true;
    _downloadCancelRequested = true;
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> init() async {
    if (_initialized) return;
    _autoCheckEnabled = await _storage.getAppUpdateAutoCheck();
    _sourceMode = AppUpdateService.parseSourceMode(await _storage.getAppUpdateSourceMode());
    _onlineUrl = await _storage.getAppUpdateOnlineUrl();
    _dismissedSignature = await _storage.getAppUpdateDismissedSignature();
    _installed = await _service.getInstalledVersion();
    _initialized = true;
    _safeNotify();

    // Dọn sạch các file APK cũ trong cache khi ứng dụng mới mở lên (tránh chiếm bộ nhớ điện thoại)
    unawaited(_service.cleanupCachedUpdates());
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    _autoCheckEnabled = enabled;
    await _storage.setAppUpdateAutoCheck(enabled);
    _safeNotify();
  }

  Future<void> setSourceMode(AppUpdateSourceMode mode) async {
    _sourceMode = mode;
    await _storage.setAppUpdateSourceMode(AppUpdateService.serializeSourceMode(mode));
    _safeNotify();
  }

  Future<void> setOnlineUrl(String rawUrl) async {
    _onlineUrl = rawUrl.trim();
    await _storage.setAppUpdateOnlineUrl(_onlineUrl);
    _safeNotify();
  }

  Future<void> dismissCurrentUpdateBanner() async {
    final rel = _availableRelease;
    if (rel == null) return;
    _dismissedSignature = rel.signature;
    await _storage.setAppUpdateDismissedSignature(_dismissedSignature);
    _safeNotify();
  }

  /// Tự kiểm tra cập nhật âm thầm 1 lần sau khi mở app (chỉ chạy khi bật tự động kiểm tra).
  Future<void> maybeAutoCheckOnLaunch({
    required bool isSecondaryMode,
    required String gatewayUrl,
  }) async {
    if (_didAutoCheckThisSession) return;
    if (!_initialized) {
      await init();
    }
    if (!_autoCheckEnabled) return;
    _didAutoCheckThisSession = true;
    await checkForUpdate(
      isSecondaryMode: isSecondaryMode,
      gatewayUrl: gatewayUrl,
      silent: true,
    );
  }

  Future<AppUpdateCheckResult?> checkForUpdate({
    required bool isSecondaryMode,
    required String gatewayUrl,
    bool silent = false,
  }) async {
    if (_phase == AppUpdatePhase.downloading || _phase == AppUpdatePhase.checking) {
      return null;
    }
    if (!_initialized) {
      await init();
    }

    if (!silent) {
      _phase = AppUpdatePhase.checking;
      _errorMessage = '';
      _statusMessage = 'Đang kiểm tra bản cập nhật mới...';
      _safeNotify();
    }

    try {
      final result = await _service.checkForUpdate(
        sourceMode: _sourceMode,
        isSecondaryMode: isSecondaryMode,
        gatewayUrl: gatewayUrl,
        onlineUrl: _onlineUrl,
      );
      _installed = result.installed;
      _checkedSources = result.checkedSources;
      _lastErrors = result.errors;
      _lastCheckedAt = result.checkedAt;

      if (result.hasUpdate && result.latest != null) {
        final next = result.latest!;
        if (_downloadedSignature != next.signature) {
          _downloadedFilePath = null;
          _downloadedSignature = null;
          _downloadedSha256 = null;
        }
        _availableRelease = next;
        _errorMessage = '';
        _phase = hasReadyDownloadedFile ? AppUpdatePhase.readyToInstall : AppUpdatePhase.available;
        _statusMessage = 'Có bản mới ${next.displayVersion} từ ${next.sourceLabel}.';
      } else {
        _availableRelease = result.latest;
        if (result.latest == null && result.errors.isNotEmpty) {
          _phase = silent ? AppUpdatePhase.idle : AppUpdatePhase.error;
          _errorMessage = silent ? '' : result.errors.join(' | ');
          _statusMessage = silent ? '' : 'Không thể kiểm tra bản cập nhật.';
        } else {
          _phase = AppUpdatePhase.upToDate;
          _errorMessage = '';
          _statusMessage = 'Bạn đang dùng phiên bản mới nhất (${_installed.displayLabel}).';
        }
      }
      _safeNotify();
      return result;
    } catch (e) {
      if (!silent) {
        _phase = AppUpdatePhase.error;
        _errorMessage = 'Lỗi kiểm tra cập nhật: $e';
        _statusMessage = '';
        _safeNotify();
      }
      return null;
    }
  }

  void cancelDownload() {
    if (_phase != AppUpdatePhase.downloading) return;
    _downloadCancelRequested = true;
    _statusMessage = 'Đang hủy tải gói cập nhật...';
    _safeNotify();
  }

  /// Tải bản cập nhật mới nhất (stream + kiểm SHA-256), tải xong tự bật trình cài đặt ngay.
  Future<AppUpdateInstallResult> startDownloadAndInstall() async {
    final release = _availableRelease;
    if (release == null) {
      return const AppUpdateInstallResult(ok: false, error: 'Chưa có bản cập nhật nào để tải.');
    }

    // Trên iOS mở thẳng link phát hành / TestFlight không cần tải binary .ipa cục bộ
    if (Platform.isIOS) {
      return await _service.installDownloadedRelease(filePath: '', release: release);
    }

    if (hasReadyDownloadedFile) {
      return await installReadyUpdate();
    }

    _downloadCancelRequested = false;
    _phase = AppUpdatePhase.downloading;
    _errorMessage = '';
    _receivedBytes = 0;
    _totalBytes = release.size;
    _statusMessage = 'Đang tải ${release.fileName} từ ${release.sourceLabel}...';
    _safeNotify();

    var lastNotifyAt = DateTime.fromMillisecondsSinceEpoch(0);
    final dl = await _service.downloadRelease(
      release,
      isCancelled: () => _downloadCancelRequested,
      onProgress: (received, total) {
        _receivedBytes = received;
        if (total > 0) _totalBytes = total;
        final now = DateTime.now();
        if (now.difference(lastNotifyAt) >= const Duration(milliseconds: 120) ||
            (total > 0 && received >= total)) {
          lastNotifyAt = now;
          _safeNotify();
        }
      },
    );

    if (!dl.ok || dl.filePath == null) {
      if (dl.cancelled) {
        _phase = AppUpdatePhase.available;
        _statusMessage = 'Đã hủy tải gói cập nhật.';
        _errorMessage = '';
      } else {
        _phase = AppUpdatePhase.error;
        _errorMessage = dl.error ?? 'Tải gói cập nhật thất bại.';
        _statusMessage = '';
      }
      _safeNotify();
      return AppUpdateInstallResult(ok: false, error: dl.error);
    }

    _downloadedFilePath = dl.filePath;
    _downloadedSignature = release.signature;
    _downloadedSha256 = dl.sha256;
    _phase = AppUpdatePhase.readyToInstall;
    _statusMessage = 'Đã tải xong và xác thực SHA-256. Đang mở trình cài đặt...';
    _safeNotify();

    // Dọn các file APK cũ trước đó (giữ lại đúng file vừa tải)
    unawaited(_service.cleanupCachedUpdates(keepFilePath: dl.filePath));

    return await installReadyUpdate();
  }

  /// Mở trình cài đặt hệ thống cho tệp cập nhật đã tải và xác thực.
  Future<AppUpdateInstallResult> installReadyUpdate() async {
    final release = _availableRelease;
    final path = _downloadedFilePath;
    if (release == null || path == null || !File(path).existsSync()) {
      return const AppUpdateInstallResult(
        ok: false,
        error: 'Chưa có tệp cập nhật hợp lệ trong bộ nhớ đệm. Hãy bấm tải lại.',
      );
    }

    _phase = AppUpdatePhase.installing;
    _errorMessage = '';
    _statusMessage = 'Đang khởi chạy trình cài đặt hệ thống...';
    _safeNotify();

    final res = await _service.installDownloadedRelease(filePath: path, release: release);
    if (res.ok) {
      _resumeInstallAfterPermission = false;
      _phase = AppUpdatePhase.readyToInstall;
      _statusMessage = res.message ?? 'Đã mở trình cài đặt.';
      _errorMessage = '';
    } else if (res.needsPermission) {
      _resumeInstallAfterPermission = true;
      _phase = AppUpdatePhase.needsPermission;
      _statusMessage = 'Cần bật quyền "Cài đặt ứng dụng không xác định" cho AI Type Agent.';
      _errorMessage = res.error ?? '';
    } else {
      _phase = AppUpdatePhase.error;
      _errorMessage = res.error ?? 'Không thể mở trình cài đặt.';
      _statusMessage = '';
    }
    _safeNotify();
    return res;
  }

  Future<bool> openInstallPermissionSettings() async {
    _resumeInstallAfterPermission = true;
    final ok = await _service.openUnknownSourcesSettings();
    _safeNotify();
    return ok;
  }

  /// Khi quay lại từ màn hình Cài đặt Android sau khi bật quyền "Cài đặt ứng dụng không xác định", tự mở lại trình cài APK.
  Future<void> onAppResumed() async {
    if (!Platform.isAndroid) return;
    _installed = await _service.getInstalledVersion();
    if (_resumeInstallAfterPermission && _installed.canRequestPackageInstalls && hasReadyDownloadedFile) {
      _resumeInstallAfterPermission = false;
      await installReadyUpdate();
      return;
    }
    _safeNotify();
  }
}
