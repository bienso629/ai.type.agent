import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/aitype_admin_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/database_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/local_config_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/storage_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/type_vn_auth_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/providers/auth_provider.dart';
import 'package:tadu_cloud_ai_agent_mobile/screens/aitype_admin/aitype_admin_screen.dart';
import 'package:tadu_cloud_ai_agent_mobile/screens/auth/login_screen.dart';

class _NoopDatabaseService implements DatabaseService {
  String? lastSwitchedUserKey;

  @override
  Future<void> switchUser(String userKey) async {
    lastSwitchedUserKey = userKey;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoopLocalConfigService implements LocalConfigService {
  String? lastSwitchedUserKey;

  @override
  Future<void> switchUser(String userKey) async {
    lastSwitchedUserKey = userKey;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockNodeBbState {
  final Map<String, Map<String, dynamic>> users;
  final Map<String, String> activeSessions = {};
  final Set<String> hiddenGroupMemberUids = {};
  int logoutCalls = 0;

  _MockNodeBbState(this.users);
}

Future<HttpServer> _startMockNodeBbServer(_MockNodeBbState state) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method.toUpperCase();
    final cookieHeader = req.headers.value('cookie') ?? '';
    String? sid;
    for (final part in cookieHeader.split(';')) {
      final kv = part.trim().split('=');
      if (kv.length == 2 && kv[0] == 'express.sid') {
        sid = kv[1];
      }
    }

    Future<void> sendJson(int status, Object body, {String? setCookie}) async {
      req.response.statusCode = status;
      req.response.headers.contentType = ContentType.json;
      if (setCookie != null) {
        req.response.headers.add(HttpHeaders.setCookieHeader, setCookie);
      }
      req.response.write(jsonEncode(body));
      await req.response.close();
    }

    if (method == 'GET' && path == '/api/config') {
      await sendJson(
        200,
        {'csrf_token': 'mock-csrf-token-123', 'loggedIn': sid != null && state.activeSessions.containsKey(sid)},
        setCookie: sid == null ? 'express.sid=prelogin-sid; Path=/; HttpOnly' : null,
      );
      return;
    }

    if (method == 'POST' && path == '/api/v3/utilities/login') {
      final csrf = req.headers.value('x-csrf-token');
      if (csrf != 'mock-csrf-token-123') {
        await sendJson(403, {'status': {'code': 'forbidden', 'message': '[[error:invalid-csrf-token]]'}});
        return;
      }
      final raw = await utf8.decoder.bind(req).join();
      final payload = jsonDecode(raw) as Map<String, dynamic>;
      final inputUser = (payload['username'] ?? '').toString().trim();
      final password = (payload['password'] ?? '').toString();

      Map<String, dynamic>? matched;
      for (final u in state.users.values) {
        if ((u['username'] == inputUser || u['email'] == inputUser) && u['password'] == password) {
          matched = u;
          break;
        }
      }
      if (matched == null) {
        await sendJson(401, {
          'status': {'code': 'unauthorized', 'message': '[[error:invalid-login-credentials]]'},
        });
        return;
      }

      final newSid = 'sid-${matched['username']}-${DateTime.now().microsecondsSinceEpoch}';
      state.activeSessions[newSid] = matched['username'] as String;
      await sendJson(
        200,
        {
          'status': {'code': 'ok', 'message': 'OK'},
          'response': {'uid': matched['uid'], 'username': matched['username']},
        },
        setCookie: 'express.sid=$newSid; Path=/; HttpOnly',
      );
      return;
    }

    if (method == 'GET' && path == '/api/me') {
      final uname = sid != null ? state.activeSessions[sid] : null;
      if (uname == null || !state.users.containsKey(uname)) {
        await sendJson(401, {'loggedIn': false, 'uid': 0});
        return;
      }
      final u = state.users[uname]!;
      await sendJson(200, {
        'loggedIn': true,
        'uid': u['uid'],
        'username': u['username'],
        'userslug': u['userslug'],
        'displayname': u['displayname'],
        'email': u['email'],
        'groups': const <dynamic>[],
      });
      return;
    }

    if (method == 'GET' && path.startsWith('/api/user/') && path.endsWith('/groups')) {
      final uname = sid != null ? state.activeSessions[sid] : null;
      if (uname == null || !state.users.containsKey(uname)) {
        await sendJson(401, {'error': 'unauthorized'});
        return;
      }
      final u = state.users[uname]!;
      final groups = (u['groups'] as List<Map<String, dynamic>>);
      await sendJson(200, {'groups': groups});
      return;
    }

    if (method == 'GET' && path.startsWith('/api/groups/')) {
      final uname = sid != null ? state.activeSessions[sid] : null;
      if (uname == null || !state.users.containsKey(uname)) {
        await sendJson(401, {'error': 'unauthorized'});
        return;
      }
      final u = state.users[uname]!;
      final uidStr = u['uid'].toString();
      final decodedSlug = Uri.decodeComponent(path.substring('/api/groups/'.length));
      final isTargetGroup = TypeVnAuthService.matchesRequiredGroup(decodedSlug);
      final isHiddenMember = isTargetGroup && state.hiddenGroupMemberUids.contains(uidStr);
      if (isTargetGroup) {
        await sendJson(200, {
          'group': {
            'slug': 'nhóm-ai-type-agent',
            'name': 'nhóm-ai-type-agent',
            'isMember': isHiddenMember,
            'members': isHiddenMember ? [{'uid': u['uid']}] : const <dynamic>[],
          },
        });
        return;
      }
      await sendJson(404, {'error': 'not-found'});
      return;
    }

    if (method == 'POST' && path == '/logout') {
      state.logoutCalls++;
      if (sid != null) {
        state.activeSessions.remove(sid);
      }
      await sendJson(200, {'ok': true});
      return;
    }

    await sendJson(404, {'error': 'not-found'});
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TypeVnAuthService.matchesRequiredGroup', () {
    test('khớp đúng nhóm nhóm-ai-type-agent dưới các biến thể slug/tên hợp lệ', () {
      expect(TypeVnAuthService.matchesRequiredGroup('nhóm-ai-type-agent'), isTrue);
      expect(TypeVnAuthService.matchesRequiredGroup('NHÓM-AI-TYPE-AGENT'), isTrue);
      expect(TypeVnAuthService.matchesRequiredGroup('nhom-ai-type-agent'), isTrue);
      expect(TypeVnAuthService.matchesRequiredGroup('nh%C3%B3m-ai-type-agent'), isTrue);
      expect(TypeVnAuthService.matchesRequiredGroup('Nhóm AI Type Agent'), isTrue);
    });

    test('từ chối các nhóm khác không khớp chính xác', () {
      expect(TypeVnAuthService.matchesRequiredGroup(''), isFalse);
      expect(TypeVnAuthService.matchesRequiredGroup('registered-users'), isFalse);
      expect(TypeVnAuthService.matchesRequiredGroup('administrators'), isFalse);
      expect(TypeVnAuthService.matchesRequiredGroup('nhóm-ai-type-agent-vip'), isFalse);
      expect(TypeVnAuthService.matchesRequiredGroup('ai-type-agent'), isFalse);
    });
  });

  group('Luồng E2E xác thực type.vn & kiểm tra nhóm nhóm-ai-type-agent', () {
    late HttpServer server;
    late _MockNodeBbState state;
    late String baseUrl;
    late StorageService storage;
    late _NoopDatabaseService db;
    late _NoopLocalConfigService localConfig;
    HttpOverrides? previousHttpOverrides;

    setUp(() async {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      storage = StorageService()..resetForTest();
      await storage.init();
      db = _NoopDatabaseService();
      localConfig = _NoopLocalConfigService();

      state = _MockNodeBbState({
        'member_user': {
          'uid': 101,
          'username': 'member_user',
          'userslug': 'member_user',
          'displayname': 'Thành Viên Hợp Lệ',
          'email': 'member@type.vn',
          'password': 'secret-password',
          'groups': <Map<String, dynamic>>[
            {'name': 'registered-users', 'slug': 'registered-users'},
            {'name': 'nhóm-ai-type-agent', 'slug': 'nh%C3%B3m-ai-type-agent'},
          ],
        },
        'outsider_user': {
          'uid': 202,
          'username': 'outsider_user',
          'userslug': 'outsider_user',
          'displayname': 'Người Ngoài Nhóm',
          'email': 'outsider@type.vn',
          'password': 'secret-password',
          'groups': <Map<String, dynamic>>[
            {'name': 'registered-users', 'slug': 'registered-users'},
          ],
        },
        'hidden_member': {
          'uid': 303,
          'username': 'hidden_member',
          'userslug': 'hidden_member',
          'displayname': 'Thành Viên Nhóm Ẩn',
          'email': 'hidden@type.vn',
          'password': 'secret-password',
          'groups': <Map<String, dynamic>>[
            {'name': 'registered-users', 'slug': 'registered-users'},
          ],
        },
      });
      state.hiddenGroupMemberUids.add('303');

      server = await _startMockNodeBbServer(state);
      baseUrl = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async {
      await server.close(force: true);
      HttpOverrides.global = previousHttpOverrides;
    });

    AuthProvider createAuthProvider({bool autoCheck = false}) {
      return AuthProvider(
        authService: TypeVnAuthService(baseUrl: baseUrl),
        storage: storage,
        db: db,
        localConfig: localConfig,
        autoCheck: autoCheck,
      );
    }

    test('từ chối khi nhập sai mật khẩu type.vn', () async {
      final auth = createAuthProvider();
      final ok = await auth.login(email: 'member_user', password: 'wrong-password');

      expect(ok, isFalse);
      expect(auth.isAuthenticated, isFalse);
      expect(auth.errorMessage, contains('không chính xác'));
      expect(await storage.isLoggedIn(), isFalse);
      expect(await storage.getAuthToken(), isNull);
    });

    test('chặn tuyệt đối tài khoản type.vn hợp lệ nhưng KHÔNG nằm trong nhóm nhóm-ai-type-agent', () async {
      final auth = createAuthProvider();
      final ok = await auth.login(email: 'outsider@type.vn', password: 'secret-password');

      expect(ok, isFalse);
      expect(auth.isAuthenticated, isFalse);
      expect(auth.errorMessage, contains('nhóm-ai-type-agent'));
      expect(await storage.isLoggedIn(), isFalse);
      expect(await storage.getAuthToken(), isNull);
      // Phiên tạm vừa tạo trên máy chủ phải được thu hồi qua /logout
      expect(state.logoutCalls, greaterThanOrEqualTo(1));
      expect(state.activeSessions, isEmpty);
    });

    test('cho phép đăng nhập và mã hóa token lưu phiên khi thuộc nhóm nhóm-ai-type-agent', () async {
      final auth = createAuthProvider();
      final ok = await auth.login(email: 'member@type.vn', password: 'secret-password');

      expect(ok, isTrue);
      expect(auth.isAuthenticated, isTrue);
      expect(auth.hasRequiredGroup, isTrue);
      expect(auth.displayLabel, 'Thành Viên Hợp Lệ');
      expect(db.lastSwitchedUserKey, 'member');
      expect(localConfig.lastSwitchedUserKey, 'member');

      // Kiểm tra cookie phiên đã được mã hóa khi lưu vào SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      final rawStored = prefs.getString('auth_token') ?? '';
      expect(rawStored.startsWith('enc:'), isTrue);
      final decrypted = await storage.getAuthToken();
      expect(decrypted, contains('express.sid=sid-member_user-'));
    });

    test('cho phép đăng nhập với thành viên thuộc nhóm ẩn qua đối chiếu /api/groups/<slug>', () async {
      final auth = createAuthProvider();
      final ok = await auth.login(email: 'hidden_member', password: 'secret-password');

      expect(ok, isTrue);
      expect(auth.isAuthenticated, isTrue);
      expect(auth.hasRequiredGroup, isTrue);
      expect(auth.displayLabel, 'Thành Viên Nhóm Ẩn');
    });

    test('checkAuthStatus từ chối token giả cũ native_local_token', () async {
      await storage.setAuthToken('native_local_token');
      await storage.setLoggedIn(true);

      final auth = createAuthProvider();
      await auth.checkAuthStatus();

      expect(auth.isAuthenticated, isFalse);
      expect(await storage.isLoggedIn(), isFalse);
      expect(await storage.getAuthToken(), isNull);
    });

    test('checkAuthStatus giữ quyền khi còn trong nhóm và thu hồi ngay khi bị gỡ khỏi nhóm nhóm-ai-type-agent', () async {
      final auth = createAuthProvider();
      expect(await auth.login(email: 'member_user', password: 'secret-password'), isTrue);

      // Giả lập khởi động lại ứng dụng khi tài khoản vẫn còn trong nhóm
      final restartedAuth1 = createAuthProvider();
      await restartedAuth1.checkAuthStatus();
      expect(restartedAuth1.isAuthenticated, isTrue);
      expect(restartedAuth1.hasRequiredGroup, isTrue);

      // Quản trị viên gỡ người dùng khỏi nhóm nhóm-ai-type-agent trên diễn đàn
      (state.users['member_user']!['groups'] as List<Map<String, dynamic>>).removeWhere(
        (g) => TypeVnAuthService.matchesRequiredGroup(g['name'].toString()),
      );

      // Lần kiểm tra tiếp theo phải chặn và xóa phiên ngay lập tức
      final restartedAuth2 = createAuthProvider();
      await restartedAuth2.checkAuthStatus();
      expect(restartedAuth2.isAuthenticated, isFalse);
      expect(restartedAuth2.errorMessage, contains('nhóm-ai-type-agent'));
      expect(await storage.isLoggedIn(), isFalse);
      expect(await storage.getAuthToken(), isNull);
    });

    test('logout xóa sạch phiên cục bộ và gọi /logout lên máy chủ', () async {
      final auth = createAuthProvider();
      expect(await auth.login(email: 'member_user', password: 'secret-password'), isTrue);
      expect(state.activeSessions, isNotEmpty);

      await auth.logout();

      expect(auth.isAuthenticated, isFalse);
      expect(await storage.isLoggedIn(), isFalse);
      expect(await storage.getAuthToken(), isNull);
      expect(state.activeSessions, isEmpty);
      expect(state.logoutCalls, greaterThanOrEqualTo(1));
    });

    test('checkAuthStatus chỉ cho phép offline grace trong 24 giờ nếu lỗi mạng và thu hồi khi quá hạn', () async {
      final auth = createAuthProvider();
      expect(await auth.login(email: 'member_user', password: 'secret-password'), isTrue);

      // Tắt server để giả lập mất mạng hoàn toàn
      await server.close(force: true);

      // Trong hạn 24 giờ sau lần xác thực hợp lệ gần nhất -> tạm giữ đăng nhập
      final offlineWithinGrace = createAuthProvider();
      await offlineWithinGrace.checkAuthStatus();
      expect(offlineWithinGrace.isAuthenticated, isTrue);

      // Quá hạn 24 giờ -> bắt buộc đăng nhập lại khi mất mạng
      await storage.setAuthVerifiedAt(DateTime.now().subtract(const Duration(hours: 25)));
      final offlineExpired = createAuthProvider();
      await offlineExpired.checkAuthStatus();
      expect(offlineExpired.isAuthenticated, isFalse);
      expect(await storage.isLoggedIn(), isFalse);
    });
  });

  group('Giao diện LoginScreen & cổng chặn ứng dụng', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService()..resetForTest();
      await storage.init();
    });

    MockClient buildMockHttpClient() {
      String? currentUser;
      http.Response jsonResponse(Object body, int status, {Map<String, String>? extraHeaders}) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          status,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            ...?extraHeaders,
          },
        );
      }

      return MockClient((http.Request req) async {
        final path = req.url.path;
        if (path == '/api/config') {
          return jsonResponse(
            {'csrf_token': 'csrf-ui-1'},
            200,
            extraHeaders: {'set-cookie': 'express.sid=pre-ui; Path=/; HttpOnly'},
          );
        }
        if (path == '/api/v3/utilities/login') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final user = (body['username'] ?? '').toString().trim();
          final pass = (body['password'] ?? '').toString();
          if (pass != 'pass123' || (user != 'allowed_dev' && user != 'blocked_user')) {
            return jsonResponse(
              {'status': {'message': '[[error:invalid-login-credentials]]'}},
              401,
            );
          }
          currentUser = user;
          return jsonResponse(
            {'status': {'code': 'ok'}},
            200,
            extraHeaders: {'set-cookie': 'express.sid=ui-sid-$user; Path=/; HttpOnly'},
          );
        }
        if (path == '/api/me') {
          if (currentUser == null) {
            return jsonResponse({'loggedIn': false, 'uid': 0}, 401);
          }
          return jsonResponse(
            {
              'loggedIn': true,
              'uid': currentUser == 'allowed_dev' ? 11 : 22,
              'username': currentUser,
              'userslug': currentUser,
              'displayname': currentUser == 'allowed_dev' ? 'Dev Nhóm Agent' : 'Khách Ngoài Nhóm',
              'email': '$currentUser@type.vn',
            },
            200,
          );
        }
        if (path.startsWith('/api/user/') && path.endsWith('/groups')) {
          final groups = currentUser == 'allowed_dev'
              ? [
                  {'name': 'nhóm-ai-type-agent', 'slug': 'nhóm-ai-type-agent'}
                ]
              : [
                  {'name': 'registered-users', 'slug': 'registered-users'}
                ];
          return jsonResponse({'groups': groups}, 200);
        }
        if (path.startsWith('/api/groups/')) {
          final slug = Uri.decodeComponent(path.substring('/api/groups/'.length));
          final isReqGroup = TypeVnAuthService.matchesRequiredGroup(slug);
          return jsonResponse(
            {
              'group': {
                'slug': slug,
                'isMember': isReqGroup && currentUser == 'allowed_dev',
                'members': const <dynamic>[],
              },
            },
            200,
          );
        }
        if (path == '/logout') {
          currentUser = null;
          return jsonResponse({'ok': true}, 200);
        }
        return jsonResponse({}, 404);
      });
    }

    testWidgets('không có nút bỏ qua đăng nhập; chặn user ngoài nhóm và mở cổng cho thành viên nhóm-ai-type-agent',
        (WidgetTester tester) async {
      final authProvider = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildMockHttpClient(),
        ),
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: authProvider,
          child: MaterialApp(
            home: Consumer<AuthProvider>(
              builder: (_, auth, _) {
                if (!auth.isAuthenticated) {
                  return const LoginScreen();
                }
                return Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('PROTECTED_APP:${auth.displayLabel}'),
                        ElevatedButton(
                          key: const ValueKey('test_logout_btn'),
                          onPressed: () => auth.logout(),
                          child: const Text('Logout'),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 50));

      // Không được tồn tại bất kỳ nút bypass nào (như "Dùng Native") và không hiện dòng gợi ý tên nhóm
      expect(find.textContaining('Dùng Native'), findsNothing);
      expect(find.textContaining('Yêu cầu thành viên nhóm'), findsNothing);
      expect(find.textContaining('PROTECTED_APP'), findsNothing);

      // 1. Thử đăng nhập bằng tài khoản KHÔNG thuộc nhóm -> bị chặn ở LoginScreen + hiện banner lỗi
      await tester.enterText(find.byKey(const ValueKey('login_username_input')), 'blocked_user');
      await tester.enterText(find.byKey(const ValueKey('login_password_input')), 'pass123');
      final submitBtn = find.byKey(const ValueKey('login_submit_button'));
      await tester.ensureVisible(submitBtn);
      await tester.pump();
      await tester.tap(submitBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(authProvider.isAuthenticated, isFalse);
      expect(find.byKey(const ValueKey('login_error_banner')), findsOneWidget);
      expect(find.textContaining('chưa nằm trong nhóm "nhóm-ai-type-agent"'), findsOneWidget);
      expect(find.textContaining('PROTECTED_APP'), findsNothing);

      // 2. Đăng nhập bằng tài khoản thuộc nhóm nhóm-ai-type-agent -> vượt qua cổng vào phần mềm
      await tester.enterText(find.byKey(const ValueKey('login_username_input')), 'allowed_dev');
      await tester.enterText(find.byKey(const ValueKey('login_password_input')), 'pass123');
      await tester.ensureVisible(submitBtn);
      await tester.pump();
      await tester.tap(submitBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(authProvider.isAuthenticated, isTrue);
      expect(find.text('PROTECTED_APP:Dev Nhóm Agent'), findsOneWidget);

      // Đợi timer thông báo AppToast.success tự đóng gọn gàng trước khi chuyển màn
      await tester.pump(const Duration(seconds: 4));

      // 3. Đăng xuất -> quay lập tức về màn hình LoginScreen
      await tester.tap(find.byKey(const ValueKey('test_logout_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(authProvider.isAuthenticated, isFalse);
      expect(find.byKey(const ValueKey('login_submit_button')), findsOneWidget);
      expect(find.textContaining('PROTECTED_APP'), findsNothing);
    });
  });

  group('Hành vi thật NodeBB v4 trên type.vn (/api/me trả String redirect & fallback /login)', () {
    late HttpServer server;
    late String baseUrl;
    HttpOverrides? previousHttpOverrides;

    int classicLoginCalls = 0;
    int v3LoginCalls = 0;
    bool v3SetsSessionCookie = true;
    final activeSessions = <String, Map<String, dynamic>>{};

    setUp(() async {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      classicLoginCalls = 0;
      v3LoginCalls = 0;
      v3SetsSessionCookie = true;
      activeSessions.clear();

      final users = <String, Map<String, dynamic>>{
        'viet_member': {
          'uid': 77,
          'username': 'Nguyễn An',
          'userslug': 'nguyễn-an',
          'displayname': '',
          'fullname': 'Nguyễn Văn An',
          'email': 'an@type.vn',
          'password': 'valid-pass',
          'groups': [
            {
              'name': 'Nhóm AI Type Agent',
              'slug': 'nhóm-ai-type-agent',
              'displayName': 'Nhóm AI Type Agent',
              'userTitle': 'Nhóm AI Type Agent',
              'hidden': 0,
              'private': 1,
            },
          ],
        },
        'int_flag_member': {
          'uid': 88,
          'username': 'int_member',
          'userslug': 'int_member',
          'displayname': 'Int Flag User',
          'email': 'int@type.vn',
          'password': 'valid-pass',
          'groups': <Map<String, dynamic>>[],
          'intFlagMember': true,
        },
        'outsider_v4': {
          'uid': 99,
          'username': 'outsider_v4',
          'userslug': 'outsider_v4',
          'displayname': 'Khách Ngoài Nhóm',
          'email': 'outsider4@type.vn',
          'password': 'valid-pass',
          'groups': [
            {'name': 'Nhóm đã mua AI Type', 'slug': 'nhóm-đã-mua-ai-type'},
          ],
        },
      };

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        final rawPath = req.uri.path;
        final method = req.method.toUpperCase();
        final cookieHeader = req.headers.value('cookie') ?? '';
        String? sid;
        for (final part in cookieHeader.split(';')) {
          final idx = part.indexOf('=');
          if (idx > 0 && part.substring(0, idx).trim() == 'express.sid') {
            sid = part.substring(idx + 1).trim();
          }
        }

        Future<void> sendJson(int status, Object body, {Map<String, String>? headers}) async {
          req.response.statusCode = status;
          req.response.headers.contentType = ContentType.json;
          headers?.forEach((k, v) => req.response.headers.add(k, v));
          req.response.write(jsonEncode(body));
          await req.response.close();
        }

        Map<String, dynamic>? findUser(String input, String pass) {
          for (final u in users.values) {
            if ((u['username'] == input || u['email'] == input || u['userslug'] == input) &&
                u['password'] == pass) {
              return u;
            }
          }
          return null;
        }

        if (method == 'GET' && rawPath == '/api/config') {
          final loggedUser = sid != null ? activeSessions[sid] : null;
          await sendJson(
            200,
            {
              'csrf_token': 'real-csrf-v4',
              'loggedIn': loggedUser != null,
              'uid': loggedUser?['uid'] ?? 0,
            },
            headers: sid == null
                ? {HttpHeaders.setCookieHeader: 'express.sid=pre-v4-sid; Path=/; Expires=Mon, 14 Dec 2026 07:05:08 GMT; HttpOnly'}
                : null,
          );
          return;
        }

        if (method == 'POST' && rawPath == '/api/v3/utilities/login') {
          v3LoginCalls++;
          if (req.headers.value('x-csrf-token') != 'real-csrf-v4' ||
              req.headers.value('origin') != baseUrl) {
            req.response.statusCode = 403;
            req.response.write('[[error:invalid-csrf-token]]');
            await req.response.close();
            return;
          }
          final payload = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          final matched = findUser((payload['username'] ?? '').toString(), (payload['password'] ?? '').toString());
          if (matched == null) {
            req.response.statusCode = 403;
            req.response.write('[[error:invalid-login-credentials]]');
            await req.response.close();
            return;
          }
          final newSid = 's%3Av4-${matched['uid']}-${DateTime.now().microsecondsSinceEpoch}';
          if (v3SetsSessionCookie) {
            activeSessions[newSid] = matched;
          }
          await sendJson(
            200,
            {
              'status': {'code': 'ok', 'message': 'OK'},
              'response': {
                'uid': matched['uid'],
                'username': matched['username'],
                'userslug': matched['userslug'],
                'email': matched['email'],
              },
            },
            headers: v3SetsSessionCookie
                ? {
                    HttpHeaders.setCookieHeader:
                        'express.sid=$newSid; Path=/; Expires=Mon, 14 Dec 2026 07:05:08 GMT; HttpOnly; Secure; SameSite=Lax',
                  }
                : null,
          );
          return;
        }

        if (method == 'POST' && rawPath == '/login') {
          classicLoginCalls++;
          final payload = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          if (req.headers.value('x-csrf-token') != 'real-csrf-v4' || payload['_csrf'] != 'real-csrf-v4') {
            req.response.statusCode = 403;
            req.response.write('[[error:invalid-csrf-token]]');
            await req.response.close();
            return;
          }
          final matched = findUser((payload['username'] ?? '').toString(), (payload['password'] ?? '').toString());
          if (matched == null) {
            req.response.statusCode = 403;
            req.response.write('[[error:invalid-login-credentials]]');
            await req.response.close();
            return;
          }
          final newSid = 's%3Aclassic-${matched['uid']}-${DateTime.now().microsecondsSinceEpoch}';
          activeSessions[newSid] = matched;
          await sendJson(
            200,
            '/',
            headers: {
              HttpHeaders.setCookieHeader:
                  'express.sid=$newSid; Path=/; Expires=Mon, 14 Dec 2026 07:05:08 GMT; HttpOnly',
            },
          );
          return;
        }

        // NodeBB v4 thật: GET /api/me trả về chuỗi JSON "/user/<encoded-userslug>" + header X-Redirect
        if (method == 'GET' && rawPath == '/api/me') {
          final loggedUser = sid != null ? activeSessions[sid] : null;
          if (loggedUser == null) {
            await sendJson(401, {
              'status': {'code': 'not-authorised', 'message': 'Một phiên đăng nhập hợp lệ không được tìm thấy.'},
              'response': {},
            });
            return;
          }
          final encodedSlug = Uri.encodeComponent(loggedUser['userslug'] as String);
          final redirectTarget = '/user/$encodedSlug';
          await sendJson(
            200,
            redirectTarget,
            headers: {'X-Redirect': redirectTarget},
          );
          return;
        }

        if (method == 'GET' && rawPath.startsWith('/api/user/') && !rawPath.endsWith('/groups')) {
          final loggedUser = sid != null ? activeSessions[sid] : null;
          if (loggedUser == null) {
            await sendJson(401, {'status': {'code': 'not-authorised'}});
            return;
          }
          final decodedSlug = Uri.decodeComponent(rawPath.substring('/api/user/'.length));
          if (decodedSlug != loggedUser['userslug']) {
            await sendJson(404, {'error': 'not-found'});
            return;
          }
          await sendJson(200, {
            'uid': loggedUser['uid'],
            'username': loggedUser['username'],
            'userslug': loggedUser['userslug'],
            'displayname': loggedUser['displayname'],
            'fullname': loggedUser['fullname'],
            'email': loggedUser['email'],
            'isSelf': true,
            'selectedGroups': const <dynamic>[],
          });
          return;
        }

        if (method == 'GET' && rawPath.startsWith('/api/user/') && rawPath.endsWith('/groups')) {
          final loggedUser = sid != null ? activeSessions[sid] : null;
          if (loggedUser == null) {
            await sendJson(401, {'status': {'code': 'not-authorised'}});
            return;
          }
          final middle = rawPath.substring('/api/user/'.length, rawPath.length - '/groups'.length);
          final decodedSlug = Uri.decodeComponent(middle);
          if (decodedSlug != loggedUser['userslug']) {
            await sendJson(404, {'error': 'not-found'});
            return;
          }
          await sendJson(200, {'groups': loggedUser['groups']});
          return;
        }

        if (method == 'GET' && rawPath.startsWith('/api/groups/')) {
          final loggedUser = sid != null ? activeSessions[sid] : null;
          if (loggedUser == null) {
            await sendJson(401, {'status': {'code': 'not-authorised'}});
            return;
          }
          final decodedSlug = Uri.decodeComponent(rawPath.substring('/api/groups/'.length));
          if (TypeVnAuthService.matchesRequiredGroup(decodedSlug)) {
            await sendJson(200, {
              'group': {
                'name': 'Nhóm AI Type Agent',
                'slug': 'nhóm-ai-type-agent',
                'displayName': 'Nhóm AI Type Agent',
                'isMember': loggedUser['intFlagMember'] == true ? 1 : 0,
                'members': const <dynamic>[],
              },
            });
            return;
          }
          await sendJson(404, {'error': 'not-found'});
          return;
        }

        if (method == 'POST' && rawPath == '/logout') {
          if (sid != null) activeSessions.remove(sid);
          await sendJson(200, {'ok': true});
          return;
        }

        await sendJson(404, {'error': 'not-found'});
      });
    });

    tearDown(() async {
      await server.close(force: true);
      HttpOverrides.global = previousHttpOverrides;
    });

    test('extractUserSlugFromRedirect phân tích đúng redirect NodeBB và từ chối /login', () {
      expect(TypeVnAuthService.extractUserSlugFromRedirect('/user/admin'), 'admin');
      expect(TypeVnAuthService.extractUserSlugFromRedirect('/user/nguy%E1%BB%85n-an'), 'nguyễn-an');
      expect(TypeVnAuthService.extractUserSlugFromRedirect('/api/user/dev_01'), 'dev_01');
      expect(TypeVnAuthService.extractUserSlugFromRedirect('https://type.vn/user/yenai?tab=1'), 'yenai');
      expect(TypeVnAuthService.extractUserSlugFromRedirect('/login'), isNull);
      expect(TypeVnAuthService.extractUserSlugFromRedirect('/login?local=1'), isNull);
      expect(TypeVnAuthService.extractUserSlugFromRedirect('/'), isNull);
    });

    test('đăng nhập thành công khi /api/me trả về chuỗi redirect "/user/<slug-tiếng-Việt>" kiểu NodeBB v4', () async {
      final service = TypeVnAuthService(baseUrl: baseUrl);
      final res = await service.login(usernameOrEmail: 'an@type.vn', password: 'valid-pass');

      expect(res.ok, isTrue, reason: res.errorMessage);
      expect(res.hasRequiredGroup, isTrue);
      expect(res.uid, 77);
      expect(res.username, 'Nguyễn An');
      expect(res.userslug, 'nguyễn-an');
      expect(res.displayName, 'Nguyễn Văn An');
      expect(res.email, 'an@type.vn');
      expect(classicLoginCalls, 0);
    });

    test('chấp nhận cờ isMember kiểu số nguyên (1) của NodeBB trên /api/groups/<slug>', () async {
      final service = TypeVnAuthService(baseUrl: baseUrl);
      final res = await service.login(usernameOrEmail: 'int_member', password: 'valid-pass');

      expect(res.ok, isTrue, reason: res.errorMessage);
      expect(res.hasRequiredGroup, isTrue);
      expect(res.uid, 88);
    });

    test('chặn người ngoài nhóm trên NodeBB v4 và thu hồi phiên ngay lập tức', () async {
      final service = TypeVnAuthService(baseUrl: baseUrl);
      final res = await service.login(usernameOrEmail: 'outsider4@type.vn', password: 'valid-pass');

      expect(res.ok, isFalse);
      expect(res.hasRequiredGroup, isFalse);
      expect(res.errorMessage, contains('nhóm-ai-type-agent'));
      expect(activeSessions, isEmpty);
    });

    test('tự động fallback sang POST /login nếu utilities/login trả 200 nhưng không gắn session cookie', () async {
      v3SetsSessionCookie = false;
      final service = TypeVnAuthService(baseUrl: baseUrl);
      final res = await service.login(usernameOrEmail: 'an@type.vn', password: 'valid-pass');

      expect(res.ok, isTrue, reason: res.errorMessage);
      expect(v3LoginCalls, 1);
      expect(classicLoginCalls, 1);
    });

    test('không gọi lặp sang POST /login khi sai mật khẩu (tránh khóa tài khoản account-locked)', () async {
      final service = TypeVnAuthService(baseUrl: baseUrl);
      final res = await service.login(usernameOrEmail: 'an@type.vn', password: 'wrong-password');

      expect(res.ok, isFalse);
      expect(res.errorMessage, contains('không chính xác'));
      expect(v3LoginCalls, 1);
      expect(classicLoginCalls, 0);
    });
  });

  group('Phân quyền Quản trị AI.Type theo nhóm nhóm-quản-trị-ai-type', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService()..resetForTest();
      await storage.init();
    });

    test('matchesAdminGroup khớp đúng nhóm nhóm-quản-trị-ai-type và từ chối nhóm khác', () {
      expect(TypeVnAuthService.matchesAdminGroup('nhóm-quản-trị-ai-type'), isTrue);
      expect(TypeVnAuthService.matchesAdminGroup('NHÓM-QUẢN-TRỊ-AI-TYPE'), isTrue);
      expect(TypeVnAuthService.matchesAdminGroup('nhom-quan-tri-ai-type'), isTrue);
      expect(
        TypeVnAuthService.matchesAdminGroup('nh%C3%B3m-qu%E1%BA%A3n-tr%E1%BB%8B-ai-type'),
        isTrue,
      );
      expect(TypeVnAuthService.matchesAdminGroup('Nhóm Quản Trị AI Type'), isTrue);

      expect(TypeVnAuthService.matchesAdminGroup(''), isFalse);
      expect(TypeVnAuthService.matchesAdminGroup('nhóm-ai-type-agent'), isFalse);
      expect(TypeVnAuthService.matchesAdminGroup('administrators'), isFalse);
      expect(TypeVnAuthService.matchesAdminGroup('nhóm-quản-trị-ai-type-2'), isFalse);
    });

    MockClient buildRoleMockClient({required bool adminStillInGroup}) {
      String? currentUser;
      http.Response jsonResponse(Object body, int status, {Map<String, String>? extraHeaders}) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          status,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            ...?extraHeaders,
          },
        );
      }

      return MockClient((http.Request req) async {
        final path = req.url.path;
        if (path == '/api/config') {
          return jsonResponse(
            {'csrf_token': 'csrf-role-1'},
            200,
            extraHeaders: {'set-cookie': 'express.sid=pre-role; Path=/; HttpOnly'},
          );
        }
        if (path == '/api/v3/utilities/login') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final user = (body['username'] ?? '').toString().trim();
          currentUser = user;
          return jsonResponse(
            {'status': {'code': 'ok'}},
            200,
            extraHeaders: {'set-cookie': 'express.sid=role-sid-$user; Path=/; HttpOnly'},
          );
        }
        if (path == '/api/me') {
          final cookie = req.headers['cookie'] ?? '';
          String? userFromCookie;
          for (final u in ['regular_member', 'public_admin', 'hidden_admin']) {
            if (cookie.contains('role-sid-$u')) {
              userFromCookie = u;
              break;
            }
          }
          final effectiveUser = userFromCookie ?? currentUser;
          if (effectiveUser == null) {
            return jsonResponse({'loggedIn': false, 'uid': 0}, 401);
          }
          currentUser = effectiveUser;
          return jsonResponse(
            {
              'loggedIn': true,
              'uid': effectiveUser == 'regular_member'
                  ? 10
                  : (effectiveUser == 'public_admin' ? 20 : 30),
              'username': effectiveUser,
              'userslug': effectiveUser,
              'displayname': effectiveUser,
              'email': '$effectiveUser@type.vn',
            },
            200,
          );
        }
        if (path.startsWith('/api/user/') && path.endsWith('/groups')) {
          final groups = <Map<String, String>>[
            {'name': 'nhóm-ai-type-agent', 'slug': 'nhóm-ai-type-agent'},
            if (currentUser == 'public_admin' && adminStillInGroup)
              {'name': 'nhóm-quản-trị-ai-type', 'slug': 'nhóm-quản-trị-ai-type'},
          ];
          return jsonResponse({'groups': groups}, 200);
        }
        if (path.startsWith('/api/groups/')) {
          final slug = Uri.decodeComponent(path.substring('/api/groups/'.length));
          final isAdminSlug = TypeVnAuthService.matchesAdminGroup(slug);
          final isHiddenAdmin = isAdminSlug && currentUser == 'hidden_admin' && adminStillInGroup;
          return jsonResponse(
            {
              'group': {
                'slug': slug,
                'isMember': isHiddenAdmin,
                'members': const <dynamic>[],
              },
            },
            200,
          );
        }
        return jsonResponse({}, 404);
      });
    }

    test('chỉ tài khoản thuộc nhóm-quản-trị-ai-type (công khai hoặc ẩn) mới có canAccessAiTypeAdmin', () async {
      // 1. Thành viên thường (chỉ có nhóm-ai-type-agent) -> không có quyền Quản trị AI.Type
      final regularAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      expect(await regularAuth.login(email: 'regular_member', password: 'ok'), isTrue);
      expect(regularAuth.isAuthenticated, isTrue);
      expect(regularAuth.hasAdminGroup, isFalse);
      expect(regularAuth.canAccessAiTypeAdmin, isFalse);

      final noopAdminService = AiTypeAdminService.forTest(
        client: MockClient((_) async => http.Response('{}', 401)),
        storage: StorageService(),
      );

      // 2. Thành viên thuộc nhóm-quản-trị-ai-type công khai -> được cấp quyền Quản trị
      final adminAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        adminService: noopAdminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      expect(await adminAuth.login(email: 'public_admin', password: 'ok'), isTrue);
      expect(adminAuth.hasAdminGroup, isTrue);
      expect(adminAuth.canAccessAiTypeAdmin, isTrue);

      // 3. Nếu bị gỡ khỏi nhóm-quản-trị-ai-type -> giữ quyền dùng app nhưng thu hồi ngay quyền Quản trị
      final revokedAdminAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: false),
        ),
        adminService: noopAdminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      await revokedAdminAuth.checkAuthStatus();
      expect(revokedAdminAuth.isAuthenticated, isTrue);
      expect(revokedAdminAuth.hasAdminGroup, isFalse);
      expect(revokedAdminAuth.canAccessAiTypeAdmin, isFalse);

      // 4. Thành viên thuộc nhóm ẩn nhóm-quản-trị-ai-type -> vẫn được nhận diện qua /api/groups/<slug>
      final hiddenAdminAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        adminService: noopAdminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      expect(await hiddenAdminAuth.login(email: 'hidden_admin', password: 'ok'), isTrue);
      expect(hiddenAdminAuth.hasAdminGroup, isTrue);
      expect(hiddenAdminAuth.canAccessAiTypeAdmin, isTrue);
    });

    testWidgets('AiTypeAdminScreen chặn tài khoản ngoài nhóm-quản-trị-ai-type và mở cho thành viên nhóm',
        (WidgetTester tester) async {
      final noopAdminService = AiTypeAdminService.forTest(
        client: MockClient((_) async => http.Response('{}', 401)),
        storage: StorageService(),
      );

      // Tài khoản thường (chỉ thuộc nhóm-ai-type-agent)
      final regularAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        adminService: noopAdminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      await regularAuth.login(email: 'regular_member', password: 'ok');

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: regularAuth,
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: AiTypeAdminScreen(adminService: noopAdminService),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('admin_access_denied_view')), findsOneWidget);
      expect(find.textContaining('nhóm-quản-trị-ai-type'), findsOneWidget);
      expect(find.byKey(const ValueKey('admin_email_input')), findsNothing);

      // Tài khoản quản trị (thuộc nhóm-quản-trị-ai-type) khi chưa có phiên admin sẵn -> cho phép vào form đăng nhập dự phòng
      final adminAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        adminService: noopAdminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      await adminAuth.login(email: 'public_admin', password: 'ok');

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: adminAuth,
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: AiTypeAdminScreen(adminService: noopAdminService),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('admin_access_denied_view')), findsNothing);
      expect(find.byKey(const ValueKey('admin_email_input')), findsOneWidget);
    });

    testWidgets('LoginScreen tắt autocorrect/suggestions cho Android và cảnh báo khoảng trắng thừa trong mật khẩu',
        (WidgetTester tester) async {
      final authProvider = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: authProvider,
          child: const MaterialApp(
            home: LoginScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      final userField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey('login_username_input')),
          matching: find.byType(TextField),
        ),
      );
      final passField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey('login_password_input')),
          matching: find.byType(TextField),
        ),
      );

      expect(userField.autocorrect, isFalse);
      expect(userField.enableSuggestions, isFalse);
      expect(passField.autocorrect, isFalse);
      expect(passField.enableSuggestions, isFalse);
      expect(passField.keyboardType, TextInputType.visiblePassword);

      // Nhập mật khẩu bị dính dấu cách cuối (rất hay gặp trên bàn phím Android / dán clipboard)
      await tester.enterText(find.byKey(const ValueKey('login_password_input')), 'secretPass ');
      await tester.pump();
      expect(find.byKey(const ValueKey('login_password_whitespace_warning')), findsOneWidget);

      // Bấm "Xóa khoảng trắng" -> tự cắt khoảng trắng thừa và ẩn cảnh báo
      await tester.ensureVisible(find.byKey(const ValueKey('login_trim_password_button')));
      await tester.tap(find.byKey(const ValueKey('login_trim_password_button')));
      await tester.pump();

      expect(find.byKey(const ValueKey('login_password_whitespace_warning')), findsNothing);
      expect(passField.controller?.text, 'secretPass');
    });

    testWidgets('đăng nhập 1 lần tự đồng bộ phiên Quản trị AI.Type và vào thẳng dashboard không hỏi đăng nhập lại',
        (WidgetTester tester) async {
      int adminLoginCalls = 0;
      int adminLogoutCalls = 0;
      Map<String, dynamic>? lastAdminLoginPayload;

      final adminMockClient = MockClient((http.Request req) async {
        http.Response okJson(Object body) => http.Response.bytes(
              utf8.encode(jsonEncode(body)),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );

        if (req.url.path.endsWith('/payment/admin-login') && req.method == 'POST') {
          adminLoginCalls++;
          lastAdminLoginPayload = jsonDecode(req.body) as Map<String, dynamic>;
          return okJson({
            'success': true,
            'data': {
              'token': 'synced-admin-session-token-999',
              'user': {'username': 'public_admin', 'email': 'public_admin@type.vn'},
            },
          });
        }
        if (req.url.path.endsWith('/payment/admin-logout') && req.method == 'POST') {
          adminLogoutCalls++;
          return okJson({'success': true});
        }
        if (req.url.path.endsWith('/payment/admin-summary')) {
          return okJson({
            'success': true,
            'data': {'monthRevenue': 0, 'totalRevenue': 0, 'monthTransactions': 0, 'totalTransactions': 0},
          });
        }
        if (req.url.path.endsWith('/payment/admin-config')) {
          return okJson({
            'success': true,
            'data': {
              'bankCode': 'VCB',
              'banks': <dynamic>[],
              'recentSmsLogs': <dynamic>[],
              'smsWebhookSecret': 'test-secret-123',
            },
          });
        }
        if (req.url.path.endsWith('/payment/transactions')) {
          return okJson({'success': true, 'data': <dynamic>[]});
        }
        if (req.url.path.endsWith('/payment/licenses')) {
          return okJson({'success': true, 'total': 0, 'data': <dynamic>[]});
        }
        return okJson({'success': true, 'data': <dynamic>[]});
      });

      final adminService = AiTypeAdminService.forTest(
        client: adminMockClient,
        storage: StorageService(),
      );

      // 1. Đăng nhập tài khoản nhóm-quản-trị-ai-type -> tự động đồng bộ X-Admin-Token ngay lập tức
      final adminAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        adminService: adminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );

      expect(await adminAuth.login(email: 'public_admin', password: 'my-secret-password'), isTrue);
      expect(adminLoginCalls, 1);
      expect(lastAdminLoginPayload?['username'], 'public_admin');
      expect(lastAdminLoginPayload?['email'], 'public_admin@type.vn');
      expect(lastAdminLoginPayload?['password'], 'my-secret-password');
      expect(await StorageService().getAiTypeAdminToken(), 'synced-admin-session-token-999');

      // 2. Mở AiTypeAdminScreen -> vào thẳng màn hình Quản trị AI.Type, KHÔNG hiện form đăng nhập lại
      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: adminAuth,
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: AiTypeAdminScreen(adminService: adminService),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('admin_email_input')), findsNothing);
      expect(find.byKey(const ValueKey('admin_access_denied_view')), findsNothing);
      expect(find.text('Quản trị AI.Type'), findsOneWidget);

      // 3. Đăng xuất ứng dụng -> tự đăng xuất và xóa sạch luôn phiên Quản trị AI.Type
      await adminAuth.logout();
      expect(adminLogoutCalls, 1);
      expect(await StorageService().getAiTypeAdminToken(), isEmpty);

      // 4. Tài khoản thường (không thuộc nhóm-quản-trị-ai-type) -> KHÔNG gọi /payment/admin-login
      await StorageService().setAiTypeAdminCredentials(
        apiUrl: 'https://apiv3.type.vn/v1',
        mode: 'session',
        token: 'stale-old-token',
        user: 'old',
      );
      final regularAuth = AuthProvider(
        authService: TypeVnAuthService(
          baseUrl: 'https://type.vn',
          client: buildRoleMockClient(adminStillInGroup: true),
        ),
        adminService: adminService,
        storage: StorageService(),
        db: _NoopDatabaseService(),
        localConfig: _NoopLocalConfigService(),
        autoCheck: false,
      );
      expect(await regularAuth.login(email: 'regular_member', password: 'ok'), isTrue);
      expect(adminLoginCalls, 1); // không tăng thêm
      expect(await StorageService().getAiTypeAdminToken(), isEmpty); // đã dọn token cũ
    });
  });
}
