import 'package:flutter/material.dart';
import '../core/services/aitype_admin_service.dart';
import '../core/services/database_service.dart';
import '../core/services/local_config_service.dart';
import '../core/services/storage_service.dart';
import '../core/services/type_vn_auth_service.dart';

class AuthProvider extends ChangeNotifier {
  static const String requiredGroupSlug = TypeVnAuthService.requiredGroupSlug;
  static const String adminGroupSlug = TypeVnAuthService.adminGroupSlug;
  static const Duration _offlineGraceDuration = Duration(hours: 24);

  final StorageService _storage;
  final DatabaseService _db;
  final LocalConfigService _localConfig;
  final TypeVnAuthService _authService;
  final AiTypeAdminService _adminService;

  bool _isLoading = false;
  bool _isCheckingAuth = true;
  bool _isAuthenticated = false;
  String? _userEmail;
  String? _userName;
  String? _username;
  String? _authToken;
  List<String> _userGroups = const [];
  String? _errorMessage;

  bool get isLoading => _isLoading;
  bool get isCheckingAuth => _isCheckingAuth;
  bool get isAuthenticated => _isAuthenticated;
  String? get userEmail => _userEmail;
  String? get userName => _userName;
  String? get username => _username;
  String? get authToken => _authToken;
  List<String> get userGroups => List.unmodifiable(_userGroups);
  String? get errorMessage => _errorMessage;
  bool get hasRequiredGroup => TypeVnAuthService.hasRequiredGroupInList(_userGroups);
  bool get hasAdminGroup => _isAuthenticated && TypeVnAuthService.hasAdminGroupInList(_userGroups);
  bool get canAccessAiTypeAdmin => hasAdminGroup;

  String get displayLabel {
    if (_userName != null && _userName!.trim().isNotEmpty) return _userName!.trim();
    if (_username != null && _username!.trim().isNotEmpty) return _username!.trim();
    if (_userEmail != null && _userEmail!.trim().isNotEmpty) return _userEmail!.trim();
    return '';
  }

  AuthProvider({
    TypeVnAuthService? authService,
    AiTypeAdminService? adminService,
    StorageService? storage,
    DatabaseService? db,
    LocalConfigService? localConfig,
    bool autoCheck = true,
  })  : _authService = authService ?? TypeVnAuthService(),
        _adminService = adminService ?? AiTypeAdminService(),
        _storage = storage ?? StorageService(),
        _db = db ?? DatabaseService(),
        _localConfig = localConfig ?? LocalConfigService() {
    if (autoCheck) {
      checkAuthStatus();
    } else {
      _isCheckingAuth = false;
    }
  }

  Future<void> checkAuthStatus() async {
    _isCheckingAuth = true;
    notifyListeners();

    try {
      final loggedIn = await _storage.isLoggedIn();
      final token = (await _storage.getAuthToken())?.trim() ?? '';
      final savedEmail = await _storage.getUserEmail();
      final savedName = await _storage.getUserName();
      final savedUsername = await _storage.getAuthUsername();
      final savedGroups = await _storage.getAuthGroups();
      final verifiedAt = await _storage.getAuthVerifiedAt();

      // Từ chối phiên giả/cũ chưa xác thực qua diễn đàn type.vn
      if (!loggedIn || token.isEmpty || token == 'native_local_token') {
        await _storage.clearAuth();
        _resetLocalState();
        _isCheckingAuth = false;
        notifyListeners();
        return;
      }

      // Kiểm tra trực tuyến lại phiên đăng nhập và quyền nhóm "nhóm-ai-type-agent" trên type.vn
      final res = await _authService.verifySession(sessionCookie: token);
      if (res.ok && res.hasRequiredGroup) {
        await _applyAuthenticatedResult(res, rememberMe: await _storage.getRememberMe());
        if (!res.hasAdminGroup) {
          await _storage.clearAiTypeAdminAuth();
        }
        _isCheckingAuth = false;
        notifyListeners();
        return;
      }

      // Nếu lỗi mạng tạm thời và phiên đã từng được xác thực nhóm hợp lệ gần đây -> cho phép dùng tạm
      if (res.isNetworkError &&
          verifiedAt != null &&
          DateTime.now().difference(verifiedAt) <= _offlineGraceDuration &&
          TypeVnAuthService.hasRequiredGroupInList(savedGroups)) {
        _authToken = token;
        _userEmail = savedEmail;
        _userName = savedName;
        _username = savedUsername;
        _userGroups = savedGroups;
        _isAuthenticated = true;
        _errorMessage = null;
        final userKey = StorageService.sanitizeUserKey(_userEmail ?? _username);
        await _db.switchUser(userKey);
        await _localConfig.switchUser(userKey);
        _isCheckingAuth = false;
        notifyListeners();
        return;
      }

      // Phiên hết hạn hoặc tài khoản đã bị gỡ khỏi nhóm "nhóm-ai-type-agent" -> thu hồi quyền ngay
      await _storage.clearAuth();
      await _storage.clearAiTypeAdminAuth();
      _resetLocalState(errorMessage: res.errorMessage);
    } catch (e) {
      _resetLocalState(errorMessage: 'Không thể kiểm tra trạng thái đăng nhập: $e');
    }

    _isCheckingAuth = false;
    notifyListeners();
  }

  Future<bool> login({
    required String email,
    required String password,
    bool rememberMe = true,
  }) async {
    final cleanInput = email.trim();
    if (cleanInput.isEmpty || password.isEmpty) {
      _errorMessage = 'Vui lòng nhập đầy đủ Tài khoản/Email và Mật khẩu type.vn.';
      notifyListeners();
      return false;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final res = await _authService.login(
        usernameOrEmail: cleanInput,
        password: password,
      );

      if (res.ok && res.hasRequiredGroup) {
        await _applyAuthenticatedResult(res, rememberMe: rememberMe);
        if (res.hasAdminGroup) {
          await _syncAiTypeAdminSession(
            res: res,
            rawLoginInput: cleanInput,
            password: password,
          );
        } else {
          await _storage.clearAiTypeAdminAuth();
        }
        _isLoading = false;
        notifyListeners();
        return true;
      }

      _resetLocalState(
        errorMessage: res.errorMessage ??
            'Tài khoản chưa nằm trong nhóm "$requiredGroupSlug" trên diễn đàn type.vn.',
      );
      _isLoading = false;
      notifyListeners();
      return false;
    } catch (e) {
      _resetLocalState(errorMessage: 'Lỗi xác thực tài khoản type.vn: $e');
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> _applyAuthenticatedResult(
    TypeVnAuthResult res, {
    required bool rememberMe,
  }) async {
    _authToken = res.sessionCookie;
    _userEmail = res.email;
    _userName = res.displayName;
    _username = res.username;
    _userGroups = res.groups;
    _isAuthenticated = true;
    _errorMessage = null;

    await _storage.setRememberMe(rememberMe);
    if (rememberMe) {
      await _storage.setAuthToken(res.sessionCookie);
      await _storage.setUserEmail(res.email);
      await _storage.setUserName(res.displayName);
      await _storage.setAuthUsername(res.username);
      await _storage.setAuthGroups(res.groups);
      await _storage.setAuthVerifiedAt(DateTime.now());
      await _storage.setLoggedIn(true);
    } else {
      await _storage.clearAuth();
    }

    final userKey = StorageService.sanitizeUserKey(res.email.isNotEmpty ? res.email : res.username);
    await _db.switchUser(userKey);
    await _localConfig.switchUser(userKey);
  }

  void _resetLocalState({String? errorMessage}) {
    _isAuthenticated = false;
    _authToken = null;
    _userEmail = null;
    _userName = null;
    _username = null;
    _userGroups = const [];
    _errorMessage = errorMessage;
  }

  /// Tự động đồng bộ mã phiên Quản trị AI.Type (X-Admin-Token) từ cùng tài khoản/mật khẩu vừa đăng nhập
  /// để người dùng nhóm `nhóm-quản-trị-ai-type` vào thẳng màn hình Quản trị không cần đăng nhập lần 2.
  Future<void> _syncAiTypeAdminSession({
    required TypeVnAuthResult res,
    required String rawLoginInput,
    required String password,
  }) async {
    try {
      final apiUrl = await _storage.getAiTypeAdminApiUrl();
      final effectiveUsername = res.username.trim().isNotEmpty ? res.username.trim() : rawLoginInput;
      final effectiveEmail = res.email.trim().isNotEmpty
          ? res.email.trim()
          : (rawLoginInput.contains('@') ? rawLoginInput : effectiveUsername);
      await _adminService.loginWithTypeVn(
        apiUrl: apiUrl,
        username: effectiveUsername,
        email: effectiveEmail,
        password: password,
        timeout: const Duration(seconds: 12),
      );
    } catch (_) {
      // Không chặn đăng nhập chính vào app nếu máy chủ apiv3.type.vn tạm không phản hồi;
      // khi đó màn hình Quản trị sẽ hiện form dự phòng.
    }
  }

  Future<void> logout() async {
    final tokenToLogout = _authToken ?? '';
    if (tokenToLogout.isNotEmpty && tokenToLogout != 'native_local_token') {
      await _authService.logout(sessionCookie: tokenToLogout);
    }
    try {
      await _adminService.logout();
    } catch (_) {
      await _storage.clearAiTypeAdminAuth();
    }
    await _storage.clearAuth();
    _resetLocalState();
    notifyListeners();
  }

  void clearError() {
    if (_errorMessage != null) {
      _errorMessage = null;
      notifyListeners();
    }
  }
}
