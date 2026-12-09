import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Kết quả xác thực tài khoản diễn đàn `type.vn` và kiểm tra quyền nhóm `nhóm-ai-type-agent` / `nhóm-quản-trị-ai-type`.
class TypeVnAuthResult {
  final bool ok;
  final bool hasRequiredGroup;
  final bool hasAdminGroup;
  final bool isNetworkError;
  final bool isSessionExpired;
  final int uid;
  final String username;
  final String userslug;
  final String displayName;
  final String email;
  final String sessionCookie;
  final List<String> groups;
  final String? errorMessage;

  const TypeVnAuthResult({
    required this.ok,
    this.hasRequiredGroup = false,
    this.hasAdminGroup = false,
    this.isNetworkError = false,
    this.isSessionExpired = false,
    this.uid = 0,
    this.username = '',
    this.userslug = '',
    this.displayName = '',
    this.email = '',
    this.sessionCookie = '',
    this.groups = const [],
    this.errorMessage,
  });
}

class _ProfileFetchResult {
  final Map<String, dynamic>? profile;
  final String? resolvedSlug;
  final bool isSessionExpired;
  final bool isNetworkError;
  final String? errorMessage;

  const _ProfileFetchResult({
    this.profile,
    this.resolvedSlug,
    this.isSessionExpired = false,
    this.isNetworkError = false,
    this.errorMessage,
  });
}

/// Dịch vụ xác thực trực tiếp với diễn đàn NodeBB `https://type.vn` và đối chiếu thành viên nhóm `nhóm-ai-type-agent`.
class TypeVnAuthService {
  static const String defaultBaseUrl = 'https://type.vn';
  static const String requiredGroupSlug = 'nhóm-ai-type-agent';
  static const String requiredGroupAsciiSlug = 'nhom-ai-type-agent';
  static const String adminGroupSlug = 'nhóm-quản-trị-ai-type';
  static const String adminGroupAsciiSlug = 'nhom-quan-tri-ai-type';
  static const String userAgent =
      'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 AI-Type-Agent/1.5.12';

  final String baseUrl;
  final http.Client _client;

  TypeVnAuthService({
    String? baseUrl,
    http.Client? client,
  })  : baseUrl = _normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
        _client = client ?? http.Client();

  static String _normalizeBaseUrl(String raw) {
    var clean = raw.trim();
    if (clean.isEmpty) return defaultBaseUrl;
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }

  static String _encodePathSegment(String raw) {
    var decoded = raw.trim();
    if (decoded.isEmpty) return '';
    try {
      decoded = Uri.decodeComponent(decoded);
    } catch (_) {}
    return Uri.encodeComponent(decoded);
  }

  static String _firstNonEmpty(Iterable<dynamic> values) {
    for (final v in values) {
      if (v == null) continue;
      final s = v.toString().trim();
      if (s.isNotEmpty && s != 'null') return s;
    }
    return '';
  }

  static bool _isTruthyFlag(dynamic value) {
    if (value == true || value == 1) return true;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  /// Trích xuất `userslug` từ chuỗi chuyển hướng của NodeBB (ví dụ `"/user/admin"`, `"/user/nguy%E1%BB%85n"`, `"/api/user/admin"`).
  static String? extractUserSlugFromRedirect(String raw) {
    var path = raw.trim();
    if (path.isEmpty) return null;

    if (path.startsWith('http://') || path.startsWith('https://')) {
      final parsed = Uri.tryParse(path);
      if (parsed == null) return null;
      path = parsed.path;
    }

    final qIdx = path.indexOf('?');
    if (qIdx >= 0) path = path.substring(0, qIdx);
    final hIdx = path.indexOf('#');
    if (hIdx >= 0) path = path.substring(0, hIdx);

    while (path.endsWith('/') && path.length > 1) {
      path = path.substring(0, path.length - 1);
    }

    String? remainder;
    final lower = path.toLowerCase();
    if (lower.startsWith('/api/user/')) {
      remainder = path.substring('/api/user/'.length);
    } else if (lower.startsWith('/user/')) {
      remainder = path.substring('/user/'.length);
    } else {
      return null;
    }

    final firstSegment = remainder.split('/').first.trim();
    if (firstSegment.isEmpty || firstSegment.toLowerCase() == 'uid') {
      return null;
    }

    try {
      return Uri.decodeComponent(firstSegment).trim();
    } catch (_) {
      return firstSegment;
    }
  }

  /// Chuyển đổi chuỗi đường dẫn redirect nội bộ của NodeBB thành đường dẫn `/api/...` an toàn.
  static String? _extractApiPathFromRedirect(String raw) {
    var path = raw.trim();
    if (path.isEmpty) return null;

    if (path.startsWith('http://') || path.startsWith('https://')) {
      final parsed = Uri.tryParse(path);
      if (parsed == null) return null;
      path = parsed.path;
    }

    final qIdx = path.indexOf('?');
    if (qIdx >= 0) path = path.substring(0, qIdx);
    final hIdx = path.indexOf('#');
    if (hIdx >= 0) path = path.substring(0, hIdx);

    if (!path.startsWith('/')) return null;
    final lower = path.toLowerCase();
    if (lower == '/login' || lower.startsWith('/login/')) return null;
    if (lower.startsWith('/api/')) return path;
    if (lower.startsWith('/user/') || lower.startsWith('/groups/')) {
      return '/api$path';
    }
    return null;
  }

  /// Bỏ dấu tiếng Việt để so khớp linh hoạt giữa `nhóm-ai-type-agent`, `nhom-ai-type-agent` hoặc `Nhóm AI Type Agent`.
  static String normalizeSlugOrName(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    try {
      s = Uri.decodeComponent(s);
    } catch (_) {}
    s = s.toLowerCase().trim();

    const Map<String, String> accents = {
      'à': 'a', 'á': 'a', 'ạ': 'a', 'ả': 'a', 'ã': 'a',
      'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ậ': 'a', 'ẩ': 'a', 'ẫ': 'a',
      'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ặ': 'a', 'ẳ': 'a', 'ẵ': 'a',
      'è': 'e', 'é': 'e', 'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e',
      'ê': 'e', 'ề': 'e', 'ế': 'e', 'ệ': 'e', 'ể': 'e', 'ễ': 'e',
      'ì': 'i', 'í': 'i', 'ị': 'i', 'ỉ': 'i', 'ĩ': 'i',
      'ò': 'o', 'ó': 'o', 'ọ': 'o', 'ỏ': 'o', 'õ': 'o',
      'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ộ': 'o', 'ổ': 'o', 'ỗ': 'o',
      'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ợ': 'o', 'ở': 'o', 'ỡ': 'o',
      'ù': 'u', 'ú': 'u', 'ụ': 'u', 'ủ': 'u', 'ũ': 'u',
      'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ự': 'u', 'ử': 'u', 'ữ': 'u',
      'ỳ': 'y', 'ý': 'y', 'ỵ': 'y', 'ỷ': 'y', 'ỹ': 'y',
      'đ': 'd',
    };

    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      buf.write(accents[ch] ?? ch);
    }
    return buf
        .toString()
        .replaceAll(RegExp(r'[\u0300-\u036f]'), '')
        .replaceAll(RegExp(r'[\s_]+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  /// So khớp linh hoạt tên/slug nhóm (UTF-8 có dấu, URL-encoded hoặc ASCII không dấu).
  static bool matchesGroup(
    String raw, {
    required String expectedSlug,
    required String expectedAsciiSlug,
  }) {
    final clean = raw.trim().toLowerCase();
    if (clean.isEmpty) return false;
    if (clean == expectedSlug || clean == expectedAsciiSlug) return true;
    try {
      final decoded = Uri.decodeComponent(clean).trim().toLowerCase();
      if (decoded == expectedSlug || decoded == expectedAsciiSlug) return true;
    } catch (_) {}
    return normalizeSlugOrName(clean) == expectedAsciiSlug;
  }

  /// Kiểm tra 1 tên/slug nhóm có khớp với nhóm bắt buộc `nhóm-ai-type-agent` hay không.
  static bool matchesRequiredGroup(String raw) => matchesGroup(
        raw,
        expectedSlug: requiredGroupSlug,
        expectedAsciiSlug: requiredGroupAsciiSlug,
      );

  static bool hasRequiredGroupInList(Iterable<String> groups) {
    for (final g in groups) {
      if (matchesRequiredGroup(g)) return true;
    }
    return false;
  }

  /// Kiểm tra 1 tên/slug nhóm có khớp với nhóm quản trị `nhóm-quản-trị-ai-type` hay không.
  static bool matchesAdminGroup(String raw) => matchesGroup(
        raw,
        expectedSlug: adminGroupSlug,
        expectedAsciiSlug: adminGroupAsciiSlug,
      );

  static bool hasAdminGroupInList(Iterable<String> groups) {
    for (final g in groups) {
      if (matchesAdminGroup(g)) return true;
    }
    return false;
  }

  static void _mergeCookies(Map<String, String> jar, http.Response response) {
    final rawSetCookie = response.headers['set-cookie'] ?? response.headers['Set-Cookie'];
    if (rawSetCookie == null || rawSetCookie.trim().isEmpty) return;

    // Tách nhiều giá trị Set-Cookie mà không cắt nhầm dấu phẩy trong Expires=Mon, 30 Nov ...
    final parts = rawSetCookie.split(RegExp(r',(?=\s*[^;=,\s]+=)'));
    for (final part in parts) {
      final firstSegment = part.split(';').first.trim();
      final eqIdx = firstSegment.indexOf('=');
      if (eqIdx <= 0) continue;
      final name = firstSegment.substring(0, eqIdx).trim();
      final value = firstSegment.substring(eqIdx + 1).trim();
      if (name.isEmpty) continue;
      if (value.isEmpty) {
        jar.remove(name);
      } else {
        jar[name] = value;
      }
    }
  }

  static String _formatCookieHeader(Map<String, String> jar) {
    return jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  static Map<String, String> _parseCookieHeader(String cookieHeader) {
    final jar = <String, String>{};
    for (final seg in cookieHeader.split(';')) {
      final trimmed = seg.trim();
      final eqIdx = trimmed.indexOf('=');
      if (eqIdx <= 0) continue;
      final name = trimmed.substring(0, eqIdx).trim();
      final value = trimmed.substring(eqIdx + 1).trim();
      if (name.isNotEmpty && value.isNotEmpty) {
        jar[name] = value;
      }
    }
    return jar;
  }

  static String _translateNodeBbError(String rawBody, int statusCode) {
    final lower = rawBody.toLowerCase();
    if (lower.contains('invalid-login-credentials') ||
        lower.contains('invalid-username-or-password') ||
        lower.contains('invalid-credentials') ||
        lower.contains('user-not-found') ||
        lower.contains('no-user') ||
        lower.contains('invalid-username') ||
        lower.contains('invalid-password')) {
      return 'Tài khoản hoặc mật khẩu type.vn không chính xác.';
    }
    if (lower.contains('ip-locked')) {
      return 'Địa chỉ IP tạm thời bị khóa trên type.vn do đăng nhập sai quá nhiều lần. Vui lòng thử lại sau hoặc đổi mạng.';
    }
    if (lower.contains('account-locked')) {
      return 'Tài khoản đang bị khóa tạm trên type.vn do nhập sai mật khẩu quá nhiều lần (khi đang bị khóa, nhập đúng mật khẩu vẫn bị từ chối cho tới khi hết hạn khóa hoặc quản trị viên mở khóa).';
    }
    if (lower.contains('user-banned')) {
      return 'Tài khoản type.vn này hiện đang bị khóa.';
    }
    if (lower.contains('email-not-confirmed')) {
      return 'Email tài khoản type.vn chưa được xác minh. Vui lòng kiểm tra hộp thư xác nhận.';
    }
    if (lower.contains('invalid-csrf-token')) {
      return 'Phiên bảo mật CSRF không hợp lệ. Vui lòng thử đăng nhập lại.';
    }
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map<String, dynamic>) {
        final status = decoded['status'];
        if (status is Map && status['message'] != null && status['message'].toString().trim().isNotEmpty) {
          return status['message'].toString().trim();
        }
        if (decoded['message'] != null && decoded['message'].toString().trim().isNotEmpty) {
          return decoded['message'].toString().trim();
        }
      }
    } catch (_) {}
    final cleaned = rawBody.trim();
    if (cleaned.isNotEmpty && cleaned.length < 180 && !cleaned.startsWith('<!DOCTYPE') && !cleaned.startsWith('<html')) {
      return cleaned;
    }
    return 'Đăng nhập type.vn thất bại (HTTP $statusCode).';
  }

  Map<String, String> _baseHeaders({
    Map<String, String>? cookieJar,
    String accept = 'application/json',
    String? refererPath,
    Map<String, String>? extra,
  }) {
    final cookieStr = (cookieJar != null && cookieJar.isNotEmpty) ? _formatCookieHeader(cookieJar) : '';
    return <String, String>{
      'Accept': accept,
      'User-Agent': userAgent,
      'Origin': baseUrl,
      'Referer': '$baseUrl${refererPath ?? '/login'}',
      if (cookieStr.isNotEmpty) 'Cookie': cookieStr,
      ...?extra,
    };
  }

  static Map<String, dynamic>? _extractLoginUserHint(String rawBody) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map<String, dynamic>) {
        if (decoded['response'] is Map<String, dynamic>) {
          return decoded['response'] as Map<String, dynamic>;
        }
        return decoded;
      }
    } catch (_) {}
    return null;
  }

  /// Đăng nhập dự phòng qua đường dẫn cổ điển `POST /login` của NodeBB (dùng khi `/api/v3/utilities/login` không hỗ trợ hoặc không gắn cookie phiên).
  Future<TypeVnAuthResult> _loginViaClassicEndpoint({
    required String cleanUser,
    required String password,
    Map<String, dynamic>? loginUserHint,
  }) async {
    final cookieJar = <String, String>{};
    final cfgRes = await _client
        .get(
          Uri.parse('$baseUrl/api/config'),
          headers: _baseHeaders(),
        )
        .timeout(const Duration(seconds: 15));

    _mergeCookies(cookieJar, cfgRes);
    if (cfgRes.statusCode < 200 || cfgRes.statusCode >= 300) {
      return TypeVnAuthResult(
        ok: false,
        isNetworkError: cfgRes.statusCode >= 500,
        errorMessage: 'Không thể khởi tạo phiên xác thực với type.vn (HTTP ${cfgRes.statusCode}).',
      );
    }

    final cfgJson = jsonDecode(utf8.decode(cfgRes.bodyBytes));
    final csrfToken = (cfgJson is Map<String, dynamic> ? cfgJson['csrf_token'] : null)?.toString().trim() ?? '';
    if (csrfToken.isEmpty) {
      return const TypeVnAuthResult(
        ok: false,
        errorMessage: 'Máy chủ type.vn không trả về mã CSRF hợp lệ.',
      );
    }

    final loginRes = await _client
        .post(
          Uri.parse('$baseUrl/login'),
          headers: _baseHeaders(
            cookieJar: cookieJar,
            accept: 'application/json, text/plain, */*',
            extra: {
              'Content-Type': 'application/json',
              'x-csrf-token': csrfToken,
            },
          ),
          body: jsonEncode({
            'username': cleanUser,
            'password': password,
            '_csrf': csrfToken,
          }),
        )
        .timeout(const Duration(seconds: 20));

    _mergeCookies(cookieJar, loginRes);
    final loginBody = utf8.decode(loginRes.bodyBytes);
    final redirectLoc = (loginRes.headers['location'] ?? '').trim().toLowerCase();
    final isRedirectSuccess = (loginRes.statusCode == 302 || loginRes.statusCode == 303) &&
        redirectLoc.isNotEmpty &&
        !redirectLoc.contains('/login');

    if (!isRedirectSuccess && (loginRes.statusCode < 200 || loginRes.statusCode >= 300)) {
      return TypeVnAuthResult(
        ok: false,
        errorMessage: _translateNodeBbError(loginBody, loginRes.statusCode),
      );
    }

    final sessionCookie = _formatCookieHeader(cookieJar);
    if (sessionCookie.isEmpty) {
      return const TypeVnAuthResult(
        ok: false,
        errorMessage: 'Đăng nhập thành công nhưng không nhận được phiên cookie từ type.vn.',
      );
    }

    return verifySession(
      sessionCookie: sessionCookie,
      loginUserHint: loginUserHint,
    );
  }

  /// Đăng nhập bằng tài khoản diễn đàn `type.vn` (username hoặc email) và kiểm tra quyền nhóm `nhóm-ai-type-agent`.
  Future<TypeVnAuthResult> login({
    required String usernameOrEmail,
    required String password,
  }) async {
    final cleanUser = usernameOrEmail.replaceAll(RegExp(r'[\u200B-\u200D\uFEFF\r\n]'), '').trim();
    if (cleanUser.isEmpty || password.isEmpty) {
      return const TypeVnAuthResult(
        ok: false,
        errorMessage: 'Vui lòng nhập đầy đủ tài khoản/email và mật khẩu type.vn.',
      );
    }

    final cookieJar = <String, String>{};
    try {
      // 1. Lấy CSRF token và cookie phiên ban đầu từ NodeBB
      final cfgRes = await _client
          .get(
            Uri.parse('$baseUrl/api/config'),
            headers: _baseHeaders(),
          )
          .timeout(const Duration(seconds: 15));

      _mergeCookies(cookieJar, cfgRes);
      if (cfgRes.statusCode < 200 || cfgRes.statusCode >= 300) {
        return TypeVnAuthResult(
          ok: false,
          isNetworkError: cfgRes.statusCode >= 500,
          errorMessage: 'Không thể khởi tạo phiên xác thực với type.vn (HTTP ${cfgRes.statusCode}).',
        );
      }

      final cfgJson = jsonDecode(utf8.decode(cfgRes.bodyBytes));
      final csrfToken = (cfgJson is Map<String, dynamic> ? cfgJson['csrf_token'] : null)?.toString().trim() ?? '';
      if (csrfToken.isEmpty) {
        return const TypeVnAuthResult(
          ok: false,
          errorMessage: 'Máy chủ type.vn không trả về mã CSRF hợp lệ.',
        );
      }

      // 2. Gửi yêu cầu đăng nhập NodeBB v3 utilities/login
      final loginRes = await _client
          .post(
            Uri.parse('$baseUrl/api/v3/utilities/login'),
            headers: _baseHeaders(
              cookieJar: cookieJar,
              extra: {
                'Content-Type': 'application/json',
                'x-csrf-token': csrfToken,
              },
            ),
            body: jsonEncode({
              'username': cleanUser,
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 20));

      _mergeCookies(cookieJar, loginRes);
      final loginBody = utf8.decode(loginRes.bodyBytes);

      // Nếu máy chủ không bật route v3 utilities/login (404/405/501) -> thử qua /login chuẩn của NodeBB
      if (loginRes.statusCode == 404 || loginRes.statusCode == 405 || loginRes.statusCode == 501) {
        final fallbackVerified = await _loginViaClassicEndpoint(
          cleanUser: cleanUser,
          password: password,
        );
        if (!fallbackVerified.ok &&
            !fallbackVerified.hasRequiredGroup &&
            !fallbackVerified.isNetworkError &&
            !fallbackVerified.isSessionExpired &&
            fallbackVerified.sessionCookie.isNotEmpty) {
          await logout(sessionCookie: fallbackVerified.sessionCookie);
        }
        return fallbackVerified;
      }

      if (loginRes.statusCode < 200 || loginRes.statusCode >= 300) {
        return TypeVnAuthResult(
          ok: false,
          errorMessage: _translateNodeBbError(loginBody, loginRes.statusCode),
        );
      }

      // Kiểm tra trường status.code nếu API trả JSON 200 nhưng báo lỗi nghiệp vụ
      try {
        final decodedLogin = jsonDecode(loginBody);
        if (decodedLogin is Map<String, dynamic>) {
          final statusObj = decodedLogin['status'];
          if (statusObj is Map) {
            final code = (statusObj['code'] ?? '').toString().trim().toLowerCase();
            if (code.isNotEmpty && code != 'ok') {
              return TypeVnAuthResult(
                ok: false,
                errorMessage: _translateNodeBbError(loginBody, loginRes.statusCode),
              );
            }
          }
        }
      } catch (_) {}

      final loginUserHint = _extractLoginUserHint(loginBody);
      final sessionCookie = _formatCookieHeader(cookieJar);
      if (sessionCookie.isEmpty) {
        final fallbackVerified = await _loginViaClassicEndpoint(
          cleanUser: cleanUser,
          password: password,
          loginUserHint: loginUserHint,
        );
        if (!fallbackVerified.ok &&
            !fallbackVerified.hasRequiredGroup &&
            !fallbackVerified.isNetworkError &&
            !fallbackVerified.isSessionExpired &&
            fallbackVerified.sessionCookie.isNotEmpty) {
          await logout(sessionCookie: fallbackVerified.sessionCookie);
        }
        return fallbackVerified;
      }

      // 3. Xác thực phiên & kiểm tra tư cách thành viên nhóm "nhóm-ai-type-agent"
      var verified = await verifySession(
        sessionCookie: sessionCookie,
        loginUserHint: loginUserHint,
      );

      // Nếu utilities/login trả 200 nhưng không gắn cookie phiên Express -> fallback qua /login để lấy express.sid hợp lệ
      if (!verified.ok && verified.isSessionExpired) {
        verified = await _loginViaClassicEndpoint(
          cleanUser: cleanUser,
          password: password,
          loginUserHint: loginUserHint,
        );
      }

      if (!verified.ok) {
        final cookieToRevoke = verified.sessionCookie.isNotEmpty ? verified.sessionCookie : sessionCookie;
        if (!verified.hasRequiredGroup &&
            !verified.isNetworkError &&
            !verified.isSessionExpired &&
            cookieToRevoke.isNotEmpty) {
          await logout(sessionCookie: cookieToRevoke);
        }
        return verified;
      }

      return verified;
    } on SocketException catch (e) {
      return TypeVnAuthResult(
        ok: false,
        isNetworkError: true,
        errorMessage: 'Không có kết nối mạng tới máy chủ type.vn: ${e.message}',
      );
    } on TimeoutException {
      return const TypeVnAuthResult(
        ok: false,
        isNetworkError: true,
        errorMessage: 'Quá thời gian chờ phản hồi từ máy chủ type.vn. Vui lòng thử lại.',
      );
    } catch (e) {
      return TypeVnAuthResult(
        ok: false,
        isNetworkError: true,
        errorMessage: 'Lỗi kết nối xác thực type.vn: $e',
      );
    }
  }

  /// Tải hồ sơ tài khoản qua `/api/user/<slug>` (hỗ trợ theo dõi 1 lần chuyển hướng JSON String của NodeBB).
  Future<_ProfileFetchResult> _fetchUserProfileBySlug({
    required String slug,
    required Map<String, String> cookieJar,
    int maxRedirects = 1,
  }) async {
    var currentSlug = slug;
    for (int hop = 0; hop <= maxRedirects; hop++) {
      final encoded = _encodePathSegment(currentSlug);
      if (encoded.isEmpty) {
        return const _ProfileFetchResult(
          isSessionExpired: true,
          errorMessage: 'Không xác định được định danh tài khoản type.vn.',
        );
      }

      final userRes = await _client
          .get(
            Uri.parse('$baseUrl/api/user/$encoded'),
            headers: _baseHeaders(cookieJar: cookieJar, refererPath: '/'),
          )
          .timeout(const Duration(seconds: 15));
      _mergeCookies(cookieJar, userRes);

      if (userRes.statusCode == 401 || userRes.statusCode == 403) {
        return const _ProfileFetchResult(
          isSessionExpired: true,
          errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
        );
      }
      if (userRes.statusCode < 200 || userRes.statusCode >= 300) {
        return _ProfileFetchResult(
          isNetworkError: userRes.statusCode >= 500,
          errorMessage: 'Không thể tải hồ sơ tài khoản trên type.vn (HTTP ${userRes.statusCode}).',
        );
      }

      final dynamic decoded = jsonDecode(utf8.decode(userRes.bodyBytes));
      if (decoded is String) {
        final nextSlug = extractUserSlugFromRedirect(decoded);
        if (nextSlug == null || nextSlug.isEmpty) {
          return const _ProfileFetchResult(
            isSessionExpired: true,
            errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
          );
        }
        currentSlug = nextSlug;
        continue;
      }

      if (decoded is Map<String, dynamic>) {
        final statusObj = decoded['status'];
        if (statusObj is Map) {
          final code = (statusObj['code'] ?? '').toString().trim().toLowerCase();
          if (code == 'not-authorised' || code == 'forbidden') {
            return const _ProfileFetchResult(
              isSessionExpired: true,
              errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
            );
          }
        }
        final profile = (decoded['response'] is Map<String, dynamic>)
            ? decoded['response'] as Map<String, dynamic>
            : decoded;
        return _ProfileFetchResult(profile: profile, resolvedSlug: currentSlug);
      }

      return const _ProfileFetchResult(
        isSessionExpired: true,
        errorMessage: 'Phản hồi hồ sơ tài khoản từ type.vn không hợp lệ.',
      );
    }

    return const _ProfileFetchResult(
      isSessionExpired: true,
      errorMessage: 'Không thể tải hồ sơ tài khoản từ type.vn.',
    );
  }

  /// Tải thông tin tài khoản đang đăng nhập từ `/api/me`.
  /// Hỗ trợ đầy đủ hành vi thật của NodeBB v3/v4 (`GET /api/me` trả về chuỗi JSON `"/user/<userslug>"` kèm header `X-Redirect`)
  /// lẫn các máy chủ/mock trả thẳng JSON Object người dùng.
  Future<_ProfileFetchResult> _fetchAuthenticatedProfile({
    required Map<String, String> cookieJar,
  }) async {
    final meRes = await _client
        .get(
          Uri.parse('$baseUrl/api/me'),
          headers: _baseHeaders(cookieJar: cookieJar, refererPath: '/'),
        )
        .timeout(const Duration(seconds: 15));
    _mergeCookies(cookieJar, meRes);

    if (meRes.statusCode == 401 || meRes.statusCode == 403) {
      return const _ProfileFetchResult(
        isSessionExpired: true,
        errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
      );
    }
    if (meRes.statusCode < 200 || meRes.statusCode >= 300) {
      return _ProfileFetchResult(
        isNetworkError: meRes.statusCode >= 500,
        errorMessage: 'Không thể kiểm tra tài khoản trên type.vn (HTTP ${meRes.statusCode}).',
      );
    }

    final rawBodyStr = utf8.decode(meRes.bodyBytes).trim();
    dynamic rawMe;
    bool parsedJson = false;
    if (rawBodyStr.isNotEmpty) {
      try {
        rawMe = jsonDecode(rawBodyStr);
        parsedJson = true;
      } catch (_) {}
    }

    // Trường hợp 1 (chuẩn NodeBB thật trên type.vn): /api/me trả về chuỗi JSON "/user/<userslug>"
    if (parsedJson && rawMe is String) {
      final slug = extractUserSlugFromRedirect(rawMe);
      if (slug == null || slug.isEmpty) {
        return const _ProfileFetchResult(
          isSessionExpired: true,
          errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
        );
      }
      return _fetchUserProfileBySlug(slug: slug, cookieJar: cookieJar);
    }

    // Trường hợp 2: /api/me trả thẳng JSON Object tài khoản (hoặc bọc trong response)
    if (parsedJson && rawMe is Map<String, dynamic>) {
      final statusObj = rawMe['status'];
      if (statusObj is Map) {
        final code = (statusObj['code'] ?? '').toString().trim().toLowerCase();
        if (code == 'not-authorised' || code == 'forbidden') {
          return const _ProfileFetchResult(
            isSessionExpired: true,
            errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
          );
        }
      }

      final meMap = (rawMe['response'] is Map<String, dynamic>)
          ? rawMe['response'] as Map<String, dynamic>
          : rawMe;

      final uid = int.tryParse(meMap['uid']?.toString() ?? '') ?? 0;
      if (uid > 0 || meMap.containsKey('loggedIn')) {
        return _ProfileFetchResult(profile: meMap);
      }

      final redirectField = _firstNonEmpty([meMap['redirect'], meMap['url']]);
      if (redirectField.isNotEmpty) {
        final slug = extractUserSlugFromRedirect(redirectField);
        if (slug != null && slug.isNotEmpty) {
          return _fetchUserProfileBySlug(slug: slug, cookieJar: cookieJar);
        }
      }
    }

    // Trường hợp 3: Kiểm tra header X-Redirect, URL sau redirect hoặc văn bản thuần "/user/<slug>"
    final xRedirect = (meRes.headers['x-redirect'] ?? meRes.headers['X-Redirect'] ?? '').trim();
    final finalUrlPath = meRes.request?.url.path ?? '';
    for (final candidate in [xRedirect, rawBodyStr, finalUrlPath]) {
      final slug = extractUserSlugFromRedirect(candidate);
      if (slug != null && slug.isNotEmpty) {
        return _fetchUserProfileBySlug(slug: slug, cookieJar: cookieJar);
      }
    }

    // Trường hợp 4 (dự phòng): kiểm tra /api/config để lấy uid đang đăng nhập -> /api/user/uid/<uid>
    try {
      final cfgRes = await _client
          .get(
            Uri.parse('$baseUrl/api/config'),
            headers: _baseHeaders(cookieJar: cookieJar, refererPath: '/'),
          )
          .timeout(const Duration(seconds: 12));
      _mergeCookies(cookieJar, cfgRes);
      if (cfgRes.statusCode >= 200 && cfgRes.statusCode < 300) {
        final cfg = jsonDecode(utf8.decode(cfgRes.bodyBytes));
        if (cfg is Map<String, dynamic>) {
          final cfgLoggedIn = _isTruthyFlag(cfg['loggedIn']);
          final cfgUid = int.tryParse(cfg['uid']?.toString() ?? '') ?? 0;
          if (!cfgLoggedIn || cfgUid <= 0) {
            return const _ProfileFetchResult(
              isSessionExpired: true,
              errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
            );
          }

          final uidRes = await _client
              .get(
                Uri.parse('$baseUrl/api/user/uid/$cfgUid'),
                headers: _baseHeaders(cookieJar: cookieJar, refererPath: '/'),
              )
              .timeout(const Duration(seconds: 12));
          _mergeCookies(cookieJar, uidRes);
          if (uidRes.statusCode >= 200 && uidRes.statusCode < 300) {
            final uidDecoded = jsonDecode(utf8.decode(uidRes.bodyBytes));
            if (uidDecoded is String) {
              final slug = extractUserSlugFromRedirect(uidDecoded);
              if (slug != null && slug.isNotEmpty) {
                return _fetchUserProfileBySlug(slug: slug, cookieJar: cookieJar);
              }
            } else if (uidDecoded is Map<String, dynamic>) {
              final map = (uidDecoded['response'] is Map<String, dynamic>)
                  ? uidDecoded['response'] as Map<String, dynamic>
                  : uidDecoded;
              return _ProfileFetchResult(profile: map);
            }
          }
        }
      }
    } catch (_) {}

    return const _ProfileFetchResult(
      isSessionExpired: true,
      errorMessage: 'Phản hồi tài khoản từ type.vn không hợp lệ.',
    );
  }

  /// Kiểm tra phiên `express.sid` hiện có trên `type.vn` và đối chiếu tài khoản có còn thuộc nhóm `nhóm-ai-type-agent` không.
  Future<TypeVnAuthResult> verifySession({
    required String sessionCookie,
    Map<String, dynamic>? loginUserHint,
  }) async {
    final cleanCookie = sessionCookie.trim();
    if (cleanCookie.isEmpty) {
      return const TypeVnAuthResult(
        ok: false,
        isSessionExpired: true,
        errorMessage: 'Chưa có phiên đăng nhập type.vn.',
      );
    }

    final cookieJar = _parseCookieHeader(cleanCookie);
    Map<String, String> buildHeaders() => _baseHeaders(cookieJar: cookieJar, refererPath: '/');

    try {
      // 1. Kiểm tra thông tin tài khoản hiện tại qua /api/me (và tự động theo /api/user/<userslug> trên NodeBB thật)
      final profileRes = await _fetchAuthenticatedProfile(cookieJar: cookieJar);
      if (profileRes.profile == null) {
        return TypeVnAuthResult(
          ok: false,
          isSessionExpired: profileRes.isSessionExpired,
          isNetworkError: profileRes.isNetworkError,
          errorMessage: profileRes.errorMessage ?? 'Phản hồi tài khoản từ type.vn không hợp lệ.',
        );
      }

      final meMap = profileRes.profile!;
      final uid = int.tryParse(meMap['uid']?.toString() ?? '') ?? 0;
      final loggedIn = meMap['loggedIn'];
      final isSelf = meMap['isSelf'];
      if (uid <= 0 || loggedIn == false || isSelf == false) {
        return const TypeVnAuthResult(
          ok: false,
          isSessionExpired: true,
          errorMessage: 'Phiên đăng nhập type.vn đã hết hạn. Vui lòng đăng nhập lại.',
        );
      }

      // Chỉ dùng dữ liệu bổ trợ từ loginUserHint khi cùng uid đã được máy chủ xác thực phiên
      final hintMatchesUid = loginUserHint != null &&
          (int.tryParse(loginUserHint['uid']?.toString() ?? '') ?? 0) == uid;
      final safeHint = hintMatchesUid ? loginUserHint : null;

      final username = _firstNonEmpty([
        meMap['username'],
        safeHint?['username'],
        profileRes.resolvedSlug,
      ]);
      final userslug = _firstNonEmpty([
        meMap['userslug'],
        profileRes.resolvedSlug,
        safeHint?['userslug'],
        username,
      ]);
      final displayName = _firstNonEmpty([
        meMap['displayname'],
        meMap['fullname'],
        safeHint?['displayname'],
        safeHint?['fullname'],
        username,
      ]);
      final email = _firstNonEmpty([
        meMap['email'],
        safeHint?['email'],
      ]);

      final foundGroups = <String>{};
      void collectGroupEntry(dynamic item) {
        if (item is String && item.trim().isNotEmpty) {
          foundGroups.add(item.trim());
        } else if (item is Map) {
          final slug = (item['slug'] ?? '').toString().trim();
          final name = (item['name'] ?? '').toString().trim();
          final grpDisplayName = (item['displayName'] ?? '').toString().trim();
          final title = (item['userTitle'] ?? '').toString().trim();
          if (slug.isNotEmpty) foundGroups.add(slug);
          if (name.isNotEmpty) foundGroups.add(name);
          if (grpDisplayName.isNotEmpty) foundGroups.add(grpDisplayName);
          if (title.isNotEmpty) foundGroups.add(title);
        }
      }

      for (final field in ['groups', 'selectedGroups', 'groupTitleArray']) {
        if (meMap[field] is List) {
          for (final g in meMap[field] as List) {
            collectGroupEntry(g);
          }
        }
      }

      // 2. Lấy danh sách đầy đủ các nhóm mà người dùng tham gia qua /api/user/<userslug>/groups
      if (userslug.isNotEmpty) {
        try {
          var groupsApiPath = '/api/user/${_encodePathSegment(userslug)}/groups';
          for (int hop = 0; hop <= 1; hop++) {
            final grpRes = await _client
                .get(
                  Uri.parse('$baseUrl$groupsApiPath'),
                  headers: buildHeaders(),
                )
                .timeout(const Duration(seconds: 15));
            _mergeCookies(cookieJar, grpRes);
            if (grpRes.statusCode < 200 || grpRes.statusCode >= 300) break;

            final grpJson = jsonDecode(utf8.decode(grpRes.bodyBytes));
            if (grpJson is String) {
              final nextPath = _extractApiPathFromRedirect(grpJson);
              if (nextPath != null && nextPath != groupsApiPath) {
                groupsApiPath = nextPath;
                continue;
              }
              break;
            }
            if (grpJson is Map<String, dynamic>) {
              final container = (grpJson['response'] is Map<String, dynamic>)
                  ? grpJson['response'] as Map<String, dynamic>
                  : grpJson;
              if (container['groups'] is List) {
                for (final g in container['groups'] as List) {
                  collectGroupEntry(g);
                }
              }
            }
            break;
          }
        } catch (_) {}
      }

      Future<bool> checkDirectGroupMembership(List<String> candidateSlugs) async {
        for (final candidateSlug in candidateSlugs) {
          final encodedSlug = _encodePathSegment(candidateSlug);
          try {
            final detailRes = await _client
                .get(
                  Uri.parse('$baseUrl/api/groups/$encodedSlug'),
                  headers: buildHeaders(),
                )
                .timeout(const Duration(seconds: 12));
            _mergeCookies(cookieJar, detailRes);
            if (detailRes.statusCode >= 200 && detailRes.statusCode < 300) {
              final detailJson = jsonDecode(utf8.decode(detailRes.bodyBytes));
              if (detailJson is Map<String, dynamic>) {
                final container = (detailJson['response'] is Map<String, dynamic>)
                    ? detailJson['response'] as Map<String, dynamic>
                    : detailJson;
                final groupObj = (container['group'] is Map<String, dynamic>)
                    ? container['group'] as Map<String, dynamic>
                    : container;

                final directMember = _isTruthyFlag(groupObj['isMember']) ||
                    _isTruthyFlag(groupObj['isOwner']) ||
                    _isTruthyFlag(container['isMember']) ||
                    _isTruthyFlag(container['isOwner']);
                bool inMembersList = false;
                if (groupObj['members'] is List) {
                  for (final m in groupObj['members'] as List) {
                    if (m is Map && (int.tryParse(m['uid']?.toString() ?? '') == uid)) {
                      inMembersList = true;
                      break;
                    }
                  }
                }
                if (directMember || inMembersList) {
                  final slug = _firstNonEmpty([groupObj['slug'], candidateSlug]);
                  if (slug.isNotEmpty) foundGroups.add(slug);
                  foundGroups.add(candidateSlug);
                  return true;
                }

                // Dự phòng khi trang chi tiết không trả trường isMember mà danh sách members bị phân trang
                if (groupObj['isMember'] == null && container['isMember'] == null) {
                  try {
                    final memRes = await _client
                        .get(
                          Uri.parse('$baseUrl/api/groups/$encodedSlug/members'),
                          headers: buildHeaders(),
                        )
                        .timeout(const Duration(seconds: 12));
                    _mergeCookies(cookieJar, memRes);
                    if (memRes.statusCode >= 200 && memRes.statusCode < 300) {
                      final memJson = jsonDecode(utf8.decode(memRes.bodyBytes));
                      if (memJson is Map<String, dynamic>) {
                        final memContainer = (memJson['response'] is Map<String, dynamic>)
                            ? memJson['response'] as Map<String, dynamic>
                            : memJson;
                        final list = memContainer['users'] is List
                            ? memContainer['users'] as List
                            : (memContainer['members'] is List ? memContainer['members'] as List : const []);
                        for (final m in list) {
                          if (m is Map && (int.tryParse(m['uid']?.toString() ?? '') == uid)) {
                            foundGroups.add(candidateSlug);
                            return true;
                          }
                        }
                      }
                    }
                  } catch (_) {}
                }
              }
            }
          } catch (_) {}
        }
        return false;
      }

      bool isMember = hasRequiredGroupInList(foundGroups);

      // 3. Đối chiếu trực tiếp trang chi tiết nhóm (hỗ trợ cả nhóm ẩn/riêng tư trên NodeBB)
      if (!isMember) {
        isMember = await checkDirectGroupMembership([requiredGroupSlug, requiredGroupAsciiSlug]);
      }

      final effectiveCookie = _formatCookieHeader(cookieJar);
      final displayAccount = username.isNotEmpty ? username : (email.isNotEmpty ? email : 'UID #$uid');

      if (!isMember) {
        return TypeVnAuthResult(
          ok: false,
          hasRequiredGroup: false,
          hasAdminGroup: false,
          uid: uid,
          username: username,
          userslug: userslug,
          displayName: displayName,
          email: email,
          sessionCookie: effectiveCookie,
          groups: foundGroups.toList(),
          errorMessage:
              'Tài khoản "$displayAccount" chưa nằm trong nhóm "$requiredGroupSlug" trên diễn đàn type.vn nên chưa được phép sử dụng phần mềm. Vui lòng liên hệ quản trị viên để được cấp quyền.',
        );
      }

      // 4. Kiểm tra quyền quản trị AI Type (nhóm "nhóm-quản-trị-ai-type", hỗ trợ cả nhóm ẩn/riêng tư)
      bool isAdminMember = hasAdminGroupInList(foundGroups);
      if (!isAdminMember) {
        isAdminMember = await checkDirectGroupMembership([adminGroupSlug, adminGroupAsciiSlug]);
      }

      return TypeVnAuthResult(
        ok: true,
        hasRequiredGroup: true,
        hasAdminGroup: isAdminMember,
        uid: uid,
        username: username,
        userslug: userslug,
        displayName: displayName.isNotEmpty ? displayName : displayAccount,
        email: email.isNotEmpty ? email : displayAccount,
        sessionCookie: effectiveCookie,
        groups: foundGroups.toList(),
      );
    } on SocketException catch (e) {
      return TypeVnAuthResult(
        ok: false,
        isNetworkError: true,
        errorMessage: 'Không thể kết nối tới type.vn để xác thực nhóm quyền: ${e.message}',
      );
    } on TimeoutException {
      return const TypeVnAuthResult(
        ok: false,
        isNetworkError: true,
        errorMessage: 'Quá thời gian chờ xác thực quyền thành viên từ type.vn.',
      );
    } catch (e) {
      return TypeVnAuthResult(
        ok: false,
        isNetworkError: true,
        errorMessage: 'Lỗi khi xác thực phiên đăng nhập type.vn: $e',
      );
    }
  }

  /// Đăng xuất phiên hiện tại trên diễn đàn `type.vn` (best-effort).
  Future<void> logout({required String sessionCookie}) async {
    final cleanCookie = sessionCookie.trim();
    if (cleanCookie.isEmpty) return;
    final cookieJar = _parseCookieHeader(cleanCookie);
    try {
      final cfgRes = await _client
          .get(
            Uri.parse('$baseUrl/api/config'),
            headers: _baseHeaders(cookieJar: cookieJar, refererPath: '/'),
          )
          .timeout(const Duration(seconds: 6));
      _mergeCookies(cookieJar, cfgRes);
      final cfgJson = jsonDecode(utf8.decode(cfgRes.bodyBytes));
      final csrf = (cfgJson is Map<String, dynamic> ? cfgJson['csrf_token'] : null)?.toString().trim() ?? '';
      if (csrf.isNotEmpty) {
        await _client
            .post(
              Uri.parse('$baseUrl/logout'),
              headers: _baseHeaders(
                cookieJar: cookieJar,
                refererPath: '/',
                extra: {'x-csrf-token': csrf},
              ),
            )
            .timeout(const Duration(seconds: 6));
      }
    } catch (_) {}
  }
}
