import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/bank_notification_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('ai_type_agent/bank_listener');

  tearDown(() {
    BankNotificationBridge.debugIsSupportedOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('BankNotificationBridge (chỉ đọc Notification của app)', () {
    test('trả về trạng thái không hỗ trợ khi không chạy trên Android', () async {
      BankNotificationBridge.debugIsSupportedOverride = false;

      final status = await BankNotificationBridge.getStatus();
      expect(status.isAndroid, isFalse);
      expect(status.permissionGranted, isFalse);
      expect(status.serviceConnected, isFalse);

      final scan = await BankNotificationBridge.scanAndSyncVietcombank();
      expect(scan.ok, isFalse);
      expect(scan.error, contains('Android'));
    });

    test('getStatus và scanAndSyncVietcombank phân tích đúng trạng thái Notification Listener', () async {
      BankNotificationBridge.debugIsSupportedOverride = true;
      final calls = <MethodCall>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call);
        switch (call.method) {
          case 'getStatus':
            return <String, dynamic>{
              'isAndroid': true,
              'permissionGranted': true,
              'serviceConnected': true,
              'enabled': true,
              'webhookUrl': 'https://apiv3.type.vn/v1/payment/bank-sms',
              'hasSecret': true,
              'allowedSenders': 'Vietcombank,VCB,VCB Digibank',
              'sdkInt': 34,
              'syncedCount': 5,
              'logs': <Map<String, dynamic>>[
                {
                  'time': '03/12 10:15:00',
                  'pkg': 'com.VCB',
                  'sender': 'VCB Digibank',
                  'message': 'SD TK 0441000725568 +225,000VND',
                  'httpCode': 200,
                  'ok': true,
                  'response': '{"success":true}',
                },
              ],
            };
          case 'scanAndSyncVietcombank':
            final args = call.arguments as Map<dynamic, dynamic>;
            return <String, dynamic>{
              'ok': true,
              'totalScanned': 9,
              'matchedVcb': 4,
              'syncedCount': args['forceRescan'] == true ? 4 : 3,
              'skippedAlreadySynced': args['forceRescan'] == true ? 0 : 1,
              'failedCount': 0,
              'remainingPending': 0,
              'rateLimited': false,
              'notificationPermissionGranted': true,
              'serviceConnected': true,
              'error': '',
              'status': <String, dynamic>{
                'isAndroid': true,
                'permissionGranted': true,
                'serviceConnected': true,
                'enabled': true,
                'webhookUrl': 'https://apiv3.type.vn/v1/payment/bank-sms',
                'hasSecret': true,
                'allowedSenders': 'Vietcombank,VCB,VCB Digibank',
                'sdkInt': 34,
                'syncedCount': 8,
                'logs': <Map<String, dynamic>>[],
              },
            };
          default:
            return null;
        }
      });

      final st = await BankNotificationBridge.getStatus();
      expect(st.isAndroid, isTrue);
      expect(st.permissionGranted, isTrue);
      expect(st.serviceConnected, isTrue);
      expect(st.syncedCount, 5);
      expect(st.logs.length, 1);

      final scan = await BankNotificationBridge.scanAndSyncVietcombank(
        forceRescan: false,
        limit: 60,
      );
      expect(scan.ok, isTrue);
      expect(scan.totalScanned, 9);
      expect(scan.matchedVcb, 4);
      expect(scan.syncedCount, 3);
      expect(scan.skippedAlreadySynced, 1);
      expect(scan.serviceConnected, isTrue);
      expect(scan.status?.syncedCount, 8);

      final forceScan = await BankNotificationBridge.scanAndSyncVietcombank(
        forceRescan: true,
        limit: 60,
      );
      expect(forceScan.syncedCount, 4);
      expect(forceScan.skippedAlreadySynced, 0);

      expect(calls.map((c) => c.method).toList(), [
        'getStatus',
        'scanAndSyncVietcombank',
        'scanAndSyncVietcombank',
      ]);
    });

    test('hỗ trợ trạng thái chạy ngầm 24/7, miễn trừ tối ưu pin và xả hàng đợi gửi bù', () async {
      BankNotificationBridge.debugIsSupportedOverride = true;
      final calls = <String>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'getStatus':
            return <String, dynamic>{
              'isAndroid': true,
              'permissionGranted': true,
              'serviceConnected': true,
              'keepAliveRunning': true,
              'batteryOptimizationIgnored': false,
              'pendingRetryCount': 2,
              'enabled': true,
              'webhookUrl': 'https://apiv3.type.vn/v1/payment/bank-sms',
              'hasSecret': true,
              'allowedSenders': 'Vietcombank,VCB,VCB Digibank',
              'sdkInt': 35,
              'syncedCount': 12,
              'logs': <Map<String, dynamic>>[],
            };
          case 'requestIgnoreBatteryOptimizations':
          case 'requestPostNotificationsPermission':
            return true;
          case 'flushPendingQueue':
            return <String, dynamic>{
              'ok': true,
              'flushed': 2,
              'remaining': 0,
              'status': <String, dynamic>{
                'isAndroid': true,
                'permissionGranted': true,
                'serviceConnected': true,
                'keepAliveRunning': true,
                'batteryOptimizationIgnored': true,
                'pendingRetryCount': 0,
                'enabled': true,
                'webhookUrl': 'https://apiv3.type.vn/v1/payment/bank-sms',
                'hasSecret': true,
                'allowedSenders': 'Vietcombank,VCB,VCB Digibank',
                'sdkInt': 35,
                'syncedCount': 14,
                'logs': <Map<String, dynamic>>[],
              },
            };
          default:
            return null;
        }
      });

      final st = await BankNotificationBridge.getStatus();
      expect(st.keepAliveRunning, isTrue);
      expect(st.batteryOptimizationIgnored, isFalse);
      expect(st.pendingRetryCount, 2);

      expect(await BankNotificationBridge.requestIgnoreBatteryOptimizations(), isTrue);
      expect(await BankNotificationBridge.requestPostNotificationsPermission(), isTrue);

      final flushed = await BankNotificationBridge.flushPendingQueue();
      expect(flushed.ok, isTrue);
      expect(flushed.flushed, 2);
      expect(flushed.remaining, 0);
      expect(flushed.status?.pendingRetryCount, 0);
      expect(flushed.status?.batteryOptimizationIgnored, isTrue);
      expect(calls, [
        'getStatus',
        'requestIgnoreBatteryOptimizations',
        'requestPostNotificationsPermission',
        'flushPendingQueue',
      ]);
    });
  });
}
