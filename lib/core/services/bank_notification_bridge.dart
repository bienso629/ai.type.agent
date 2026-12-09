import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class BankListenerStatus {
  final bool isAndroid;
  final bool permissionGranted;
  final bool serviceConnected;
  final bool keepAliveRunning;
  final bool batteryOptimizationIgnored;
  final int pendingRetryCount;
  final bool enabled;
  final String webhookUrl;
  final bool hasSecret;
  final String allowedSenders;
  final int sdkInt;
  final int syncedCount;
  final List<Map<String, dynamic>> logs;

  const BankListenerStatus({
    required this.isAndroid,
    required this.permissionGranted,
    required this.serviceConnected,
    this.keepAliveRunning = false,
    this.batteryOptimizationIgnored = false,
    this.pendingRetryCount = 0,
    required this.enabled,
    required this.webhookUrl,
    required this.hasSecret,
    required this.allowedSenders,
    required this.sdkInt,
    required this.syncedCount,
    required this.logs,
  });

  factory BankListenerStatus.unsupported() => const BankListenerStatus(
        isAndroid: false,
        permissionGranted: false,
        serviceConnected: false,
        keepAliveRunning: false,
        batteryOptimizationIgnored: false,
        pendingRetryCount: 0,
        enabled: false,
        webhookUrl: 'https://apiv3.type.vn/v1/payment/bank-sms',
        hasSecret: false,
        allowedSenders: 'Vietcombank,VCB,VCB Digibank',
        sdkInt: 0,
        syncedCount: 0,
        logs: [],
      );

  factory BankListenerStatus.fromMap(Map<dynamic, dynamic> map) {
    final rawLogs = (map['logs'] as List<dynamic>?) ?? const [];
    final parsedLogs = rawLogs
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();

    return BankListenerStatus(
      isAndroid: map['isAndroid'] == true,
      permissionGranted: map['permissionGranted'] == true,
      serviceConnected: map['serviceConnected'] == true,
      keepAliveRunning: map['keepAliveRunning'] == true,
      batteryOptimizationIgnored: map['batteryOptimizationIgnored'] == true,
      pendingRetryCount: (map['pendingRetryCount'] as num?)?.toInt() ?? 0,
      enabled: map['enabled'] == true,
      webhookUrl: (map['webhookUrl'] ?? 'https://apiv3.type.vn/v1/payment/bank-sms').toString(),
      hasSecret: map['hasSecret'] == true,
      allowedSenders: (map['allowedSenders'] ?? 'Vietcombank,VCB,VCB Digibank').toString(),
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      syncedCount: (map['syncedCount'] as num?)?.toInt() ?? 0,
      logs: parsedLogs,
    );
  }
}

class BankScanSyncResult {
  final bool ok;
  final int totalScanned;
  final int matchedVcb;
  final int syncedCount;
  final int skippedAlreadySynced;
  final int failedCount;
  final int remainingPending;
  final bool rateLimited;
  final bool notificationPermissionGranted;
  final bool serviceConnected;
  final String error;
  final BankListenerStatus? status;

  const BankScanSyncResult({
    required this.ok,
    this.totalScanned = 0,
    this.matchedVcb = 0,
    this.syncedCount = 0,
    this.skippedAlreadySynced = 0,
    this.failedCount = 0,
    this.remainingPending = 0,
    this.rateLimited = false,
    this.notificationPermissionGranted = false,
    this.serviceConnected = false,
    this.error = '',
    this.status,
  });

  factory BankScanSyncResult.fromMap(Map<dynamic, dynamic> map) {
    final rawStatus = map['status'];
    return BankScanSyncResult(
      ok: map['ok'] == true,
      totalScanned: (map['totalScanned'] as num?)?.toInt() ?? 0,
      matchedVcb: (map['matchedVcb'] as num?)?.toInt() ?? 0,
      syncedCount: (map['syncedCount'] as num?)?.toInt() ?? 0,
      skippedAlreadySynced: (map['skippedAlreadySynced'] as num?)?.toInt() ?? 0,
      failedCount: (map['failedCount'] as num?)?.toInt() ?? 0,
      remainingPending: (map['remainingPending'] as num?)?.toInt() ?? 0,
      rateLimited: map['rateLimited'] == true,
      notificationPermissionGranted: map['notificationPermissionGranted'] == true,
      serviceConnected: map['serviceConnected'] == true,
      error: (map['error'] ?? '').toString(),
      status: rawStatus is Map ? BankListenerStatus.fromMap(rawStatus) : null,
    );
  }
}

class BankNotificationBridge {
  static const MethodChannel _channel = MethodChannel('ai_type_agent/bank_listener');

  @visibleForTesting
  static bool? debugIsSupportedOverride;

  static bool get isSupported => debugIsSupportedOverride ?? Platform.isAndroid;

  static Future<BankListenerStatus> getStatus() async {
    if (!isSupported) return BankListenerStatus.unsupported();
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('getStatus');
      if (res == null) return BankListenerStatus.unsupported();
      return BankListenerStatus.fromMap(res);
    } catch (_) {
      return BankListenerStatus.unsupported();
    }
  }

  static Future<bool> openNotificationSettings() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('openNotificationSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openAppDetailsSettings() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('openAppDetailsSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestIgnoreBatteryOptimizations() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestPostNotificationsPermission() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('requestPostNotificationsPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<({bool ok, int flushed, int remaining, BankListenerStatus? status})> flushPendingQueue() async {
    if (!isSupported) {
      return (ok: false, flushed: 0, remaining: 0, status: null);
    }
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('flushPendingQueue');
      if (res == null) {
        return (ok: false, flushed: 0, remaining: 0, status: null);
      }
      final rawStatus = res['status'];
      return (
        ok: res['ok'] == true,
        flushed: (res['flushed'] as num?)?.toInt() ?? 0,
        remaining: (res['remaining'] as num?)?.toInt() ?? 0,
        status: rawStatus is Map ? BankListenerStatus.fromMap(rawStatus) : null,
      );
    } catch (_) {
      return (ok: false, flushed: 0, remaining: 0, status: null);
    }
  }

  static Future<BankListenerStatus> saveConfig({
    required bool enabled,
    required String webhookUrl,
    String? webhookSecret,
    required String allowedSenders,
  }) async {
    if (!isSupported) return BankListenerStatus.unsupported();
    final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('saveConfig', {
      'enabled': enabled,
      'webhookUrl': webhookUrl,
      if (webhookSecret != null && webhookSecret.trim().isNotEmpty)
        'webhookSecret': webhookSecret.trim(),
      'allowedSenders': allowedSenders,
    });
    if (res == null) return BankListenerStatus.unsupported();
    return BankListenerStatus.fromMap(res);
  }

  static Future<BankScanSyncResult> scanAndSyncVietcombank({
    bool forceRescan = false,
    int limit = 60,
  }) async {
    if (!isSupported) {
      return const BankScanSyncResult(
        ok: false,
        error: 'Tính năng quét thông báo Vietcombank chỉ hỗ trợ trên điện thoại Android.',
      );
    }
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('scanAndSyncVietcombank', {
        'forceRescan': forceRescan,
        'limit': limit,
      });
      if (res == null) {
        return const BankScanSyncResult(
          ok: false,
          error: 'Không nhận được kết quả quét thông báo từ hệ thống Android.',
        );
      }
      return BankScanSyncResult.fromMap(res);
    } catch (e) {
      return BankScanSyncResult(
        ok: false,
        error: 'Lỗi quét thông báo Vietcombank: $e',
      );
    }
  }

  static Future<void> clearLogs() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<bool>('clearLogs');
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> sendTestForward({
    required String sender,
    required String message,
  }) async {
    if (!isSupported) {
      return {'ok': false, 'httpCode': 0, 'response': 'Chỉ hỗ trợ trên Android'};
    }
    final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('sendTestForward', {
      'sender': sender,
      'message': message,
    });
    if (res == null) {
      return {'ok': false, 'httpCode': 0, 'response': 'Không nhận được phản hồi'};
    }
    return res.map((k, v) => MapEntry(k.toString(), v));
  }
}
