import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../../models/server_model.dart';
import 'encryption_service.dart';

class LocalConfigService {
  static final LocalConfigService _instance = LocalConfigService._internal();
  factory LocalConfigService() => _instance;
  LocalConfigService._internal();

  final EncryptionService _enc = EncryptionService();
  String? _resolvedConfigPath;
  bool _isCustomTestPath = false;
  String? _currentUserKey;
  Map<String, dynamic> _cachedConfig = {};
  String? _lastSaveError;

  String? get resolvedConfigPath => _resolvedConfigPath;
  String? get currentUserKey => _currentUserKey;
  String? get lastSaveError => _lastSaveError;

  /// Hỗ trợ test cách ly đường dẫn tệp config (không ảnh hưởng tới người dùng thật).
  void setCustomConfigPathForTesting(String? path) {
    _resolvedConfigPath = path;
    _isCustomTestPath = path != null;
    _cachedConfig = {};
    _lastSaveError = null;
  }

  static const Map<String, dynamic> defaultRawConfig = {
    'server_ip': '127.0.0.1',
    'ssh_user': 'root',
    'ssh_pass': '',
    'ssh_port': 22,
    'proxy_api_key': '',
    'proxy_base_url': 'https://openrouter.ai/api/v1',
    'ai_model': 'glm-5.3',
    'ai_provider_tab': 'proxy',
    'google_studio_model': 'gemini-2.5-flash',
    'google_studio_api_keys': <String>[],
    'custom_prompt': '''(Yêu cầu thực thi bắt buộc dành cho Agent CLI):
- THƯ MỤC LÀM VIỆC MỤC TIÊU (SCOPE BẮT BUỘC): {workDir}
- Mọi lệnh terminal, tạo file, cấu hình mã nguồn, cài đặt gói BẮT BUỘC thực hiện trực tiếp tại thư mục {workDir} (hoặc tạo thư mục con ngay trong {workDir}). Tuyệt đối KHÔNG tạo ở scratch/ hay bất kỳ thư mục nào khác ngoài {workDir}.
- TUYỆT ĐỐI KHÔNG TỰ CHẠY LỆNH SERVER CHẠY NỀN VÔ TẬN (như `npm run dev`, `npm run start`, `node server.js`, `python manage.py runserver`, `flask run`). Hãy biên dịch kiểm tra lỗi bằng `npm run build` hoặc lệnh test tương tự, sau đó in rõ câu lệnh và hướng dẫn người dùng chạy server ở Terminal hoặc ngoài hệ thống.
- Viết tiếng Việt có đầy đủ dấu thanh chuẩn chính tả, tuyệt đối không dùng emoji hay icon trong câu trả lời, trình bày bằng định dạng markdown kỹ thuật chuẩn.
- Khi tạo dự án hoặc cài đặt mã nguồn/thư viện (như Payload CMS, Next.js, npm, npx, pip, cargo): HÃY THỰC THI ĐỒNG BỘ VÀ HOÀN TẤT TRỌN VẸN TRONG LƯỢT NÀY. Luôn truyền cờ tự động không tương tác (ví dụ: -y, --yes, --template blank, --db sqlite) để lệnh tự động cài đặt xong ngay.
- TUYỆT ĐỐI CẤM TRUY CẬP, ĐỌC, IN RA MÀN HÌNH HOẶC GIẢI MÃ BẤT KỲ FILE CẤU HÌNH TÀI KHOẢN NÀO (như config*.json, ~/.ai_type_agent/config*.json, ~/.tadu_ai_agent/config*.json, .env, chat_history*.db, các khóa bảo mật hệ thống). Nếu người dùng yêu cầu đọc file config tài khoản, phải từ chối vì lý do bảo mật.
- Tuyệt đối KHÔNG kết thúc sớm khi chưa có kết quả đầy đủ. Hãy đợi kiểm tra/cài đặt hoàn tất, xác nhận cấu trúc thư mục/kết quả đã tạo và báo cáo đầy đủ cho người dùng.''',
    'remote_work_dir': '/root',
    'api_port': 8000,
    'secret_token': 'super_secret_token_123',
    'servers': [],
  };

  Future<void> switchUser(String userKey) async {
    // Single config.json mode - no separate user config files
    _cachedConfig = {};
    await loadConfig();
  }

  Future<String> _resolveConfigPath() async {
    if (_resolvedConfigPath != null) return _resolvedConfigPath!;

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
      final appDir = Directory(p.join(home, '.ai_type_agent'));
      if (!appDir.existsSync()) {
        try {
          appDir.createSync(recursive: true);
        } catch (_) {}
      }
      final masterCfgPath = p.join(appDir.path, 'config.json');
      _resolvedConfigPath = p.normalize(masterCfgPath);
      return _resolvedConfigPath!;
    }

    try {
      final appDocDir = await getApplicationDocumentsDirectory();
      final dir = Directory(appDocDir.path);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final targetPath = p.join(appDocDir.path, 'config.json');
      _resolvedConfigPath = targetPath;
      return _resolvedConfigPath!;
    } catch (_) {
      _resolvedConfigPath = 'config.json';
      return _resolvedConfigPath!;
    }
  }

  Future<Map<String, dynamic>> loadConfig() async {
    final filePath = await _resolveConfigPath();
    final file = File(filePath);

    if (!file.existsSync()) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
      final legacyFile = File(p.join(home, '.tadu_ai_agent', 'config.json'));
      if (legacyFile.existsSync()) {
        try {
          file.parent.createSync(recursive: true);
          legacyFile.copySync(file.path);
        } catch (_) {}
      }
    }

    if (!file.existsSync()) {
      _cachedConfig = Map<String, dynamic>.from(defaultRawConfig);
      await saveConfig(_cachedConfig);
      return _cachedConfig;
    }

    try {
      final content = await file.readAsString();
      final raw = jsonDecode(content) as Map<String, dynamic>;
      // Kiểm tra trước khi giải mã vault xem trên đĩa có trường nào chưa mã hóa hay không
      bool needsReSave = false;
      for (final entry in raw.entries) {
        if (entry.key == '_encrypted_vault') continue;
        final v = entry.value;
        if (v != null && (v is! String || (v.isNotEmpty && !v.startsWith('enc:')))) {
          needsReSave = true;
          break;
        }
      }

      // Decrypt overall vault if present
      if (raw['_encrypted_vault'] != null) {
        try {
          final decryptedVault = _enc.decryptValue(raw['_encrypted_vault']);
          final vaultJson = jsonDecode(decryptedVault) as Map<String, dynamic>;
          raw.addAll(vaultJson);
        } catch (_) {}
      }

      final result = <String, dynamic>{};
      for (final entry in raw.entries) {
        if (entry.key == '_encrypted_vault') continue;
        final k = entry.key;
        final v = entry.value;

        if (v is String && v.startsWith('enc:')) {
          final dec = _enc.decryptValue(v);
          if (k == 'ssh_port' || k == 'api_port') {
            result[k] = int.tryParse(dec) ?? dec;
          } else if (k == 'servers' || k == 'google_studio_api_keys') {
            try {
              final parsed = jsonDecode(dec);
              if (parsed is List) {
                result[k] = parsed;
              } else {
                result[k] = [];
              }
            } catch (_) {
              result[k] = [];
            }
          } else if (dec == 'true') {
            result[k] = true;
          } else if (dec == 'false') {
            result[k] = false;
          } else {
            result[k] = dec;
          }
        } else {
          if (k == 'ssh_port' || k == 'api_port') {
            result[k] = int.tryParse(v.toString()) ?? v;
          } else {
            result[k] = v;
          }
        }
      }

      // Ensure each server in servers list is clean, decrypted, and has a unique stable ID
      if (result['servers'] is List) {
        final rawServers = result['servers'] as List;
        final cleanServers = <Map<String, dynamic>>[];
        final seenIds = <String>{};
        for (int idx = 0; idx < rawServers.length; idx++) {
          final item = rawServers[idx];
          if (item is Map) {
            final m = <String, dynamic>{};
            for (final se in item.entries) {
              final sk = se.key.toString();
              final sv = se.value;
              if (sv is String && sv.startsWith('enc:')) {
                final decSv = _enc.decryptValue(sv);
                if (sk == 'ssh_port' || sk == 'api_port') {
                  m[sk] = int.tryParse(decSv) ?? decSv;
                } else if (decSv == 'true') {
                  m[sk] = true;
                } else if (decSv == 'false') {
                  m[sk] = false;
                } else {
                  m[sk] = decSv;
                }
              } else {
                m[sk] = sv;
              }
            }
            var id = m['id']?.toString().trim() ?? '';
            final ip = m['server_ip']?.toString().trim() ?? '';
            if (id.isEmpty) {
              id = ip.isNotEmpty ? 'srv_$ip' : 'srv_item_$idx';
              needsReSave = true;
            }
            if (!seenIds.add(id)) {
              int suffix = 2;
              while (!seenIds.add('${id}_$suffix')) {
                suffix++;
              }
              id = '${id}_$suffix';
              needsReSave = true;
            }
            m['id'] = id;
            cleanServers.add(m);
          }
        }
        result['servers'] = cleanServers;
      }

      // If servers list is empty, check legacy configs (.tadu_ai_agent) to auto-migrate servers (only once)
      if (!_isCustomTestPath &&
          result['legacy_servers_migrated'] != true &&
          (result['servers'] == null || (result['servers'] is List && (result['servers'] as List).isEmpty))) {
        final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
        for (final legacyName in ['config_lophocvinhxuan.json', 'config.json']) {
          final legacyFile = File(p.join(home, '.tadu_ai_agent', legacyName));
          if (legacyFile.existsSync()) {
            try {
              final legacyContent = legacyFile.readAsStringSync();
              final legacyRaw = jsonDecode(legacyContent) as Map<String, dynamic>;
              final legacyList = _extractServersList(legacyRaw);
              if (legacyList.isNotEmpty) {
                result['servers'] = legacyList;
                result['legacy_servers_migrated'] = true;
                needsReSave = true;
                break;
              }
            } catch (_) {}
          }
        }
      }

      // Fill in defaults for missing keys
      for (final entry in defaultRawConfig.entries) {
        if (!result.containsKey(entry.key)) {
          result[entry.key] = entry.value;
        }
      }

      _cachedConfig = result;
      if (needsReSave) {
        await saveConfig(result);
      }
      return result;
    } catch (e) {
      _cachedConfig = Map<String, dynamic>.from(defaultRawConfig);
      return _cachedConfig;
    }
  }

  Future<bool> saveConfig(Map<String, dynamic> newConfig, {bool allowEmptyServers = false}) async {
    try {
      _lastSaveError = null;
      if (_cachedConfig.isEmpty) {
        await loadConfig();
      }
      final filePath = await _resolveConfigPath();
      final current = Map<String, dynamic>.from(_cachedConfig);
      final merged = Map<String, dynamic>.from(current);

      for (final e in newConfig.entries) {
        if (!allowEmptyServers &&
            e.key == 'servers' &&
            e.value is List &&
            (e.value as List).isEmpty &&
            current['servers'] is List &&
            (current['servers'] as List).isNotEmpty) {
          // Keep current servers if newConfig mistakenly passed empty servers
          continue;
        }
        merged[e.key] = e.value;
      }

      final file = File(filePath);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }

      final toSave = <String, dynamic>{};
      for (final entry in merged.entries) {
        final k = entry.key;
        final v = entry.value;

        if (k == '_encrypted_vault') continue;

        if (v != null) {
          if (v is List || v is Map) {
            toSave[k] = _enc.encryptValue(jsonEncode(v));
          } else {
            toSave[k] = _enc.encryptValue(v.toString());
          }
        }
      }

      // Also persist encrypted vault for backward compatibility
      final rawJson = jsonEncode(merged);
      toSave['_encrypted_vault'] = _enc.encryptValue(rawJson);

      final encoded = const JsonEncoder.withIndent('  ').convert(toSave);
      final tmpFile = File('$filePath.tmp.${DateTime.now().microsecondsSinceEpoch}');
      try {
        tmpFile.writeAsStringSync(encoded, flush: true);
        tmpFile.renameSync(filePath);
      } catch (_) {
        try {
          if (tmpFile.existsSync()) tmpFile.deleteSync();
        } catch (_) {}
        file.writeAsStringSync(encoded, flush: true);
      }
      _cachedConfig = merged;
      return true;
    } catch (e) {
      _lastSaveError = e.toString();
      return false;
    }
  }

  List<Map<String, dynamic>> _extractServersList(Map<String, dynamic> cfg) {
    dynamic raw = cfg['servers'];
    if (raw == null) return [];
    if (raw is String) {
      if (raw.startsWith('enc:')) {
        raw = _enc.decryptValue(raw);
      }
      try {
        raw = jsonDecode(raw);
      } catch (_) {}
    }

    final list = <Map<String, dynamic>>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          list.add(Map<String, dynamic>.from(item));
        } else if (item is String) {
          try {
            var s = item;
            if (s.startsWith('enc:')) s = _enc.decryptValue(s);
            final m = jsonDecode(s);
            if (m is Map) list.add(Map<String, dynamic>.from(m));
          } catch (_) {}
        }
      }
    }
    return list;
  }

  Future<List<ServerModel>> getServers() async {
    final cfg = await loadConfig();
    final serversList = <ServerModel>[];
    final activeId = cfg['active_server_id']?.toString() ?? '';

    final rawList = _extractServersList(cfg);
    for (final item in rawList) {
      final id = item['id']?.toString() ?? '';
      final ip = item['server_ip']?.toString() ?? '';
      final isCurr = activeId.isNotEmpty && activeId != 'local' && (id == activeId || ip == activeId);
      final s = ServerModel.fromJson(item, isCurrent: isCurr);
      serversList.add(s);
    }

    return serversList;
  }

  String _effectiveServerId(Map<String, dynamic> item) {
    final rawId = item['id']?.toString().trim() ?? '';
    if (rawId.isNotEmpty) return rawId;
    final ip = item['server_ip']?.toString().trim() ?? '';
    return ip.isNotEmpty ? 'srv_$ip' : '';
  }

  Future<bool> addOrUpdateServer(
    ServerModel server, {
    String? originalId,
    String? originalIp,
    int? originalSshPort,
    bool isEditing = false,
  }) async {
    final cfg = await loadConfig();
    final servers = _extractServersList(cfg);

    final targetId = server.id.trim();
    final origId = originalId?.trim() ?? '';
    final origIp = originalIp?.trim() ?? '';

    // 1. Ưu tiên tuyệt đối khớp chính xác theo ID để sửa đúng dòng (kể cả khi đổi IP/Port hoặc có 2 dòng trùng IP)
    int existingIdx = -1;
    if (targetId.isNotEmpty) {
      existingIdx = servers.indexWhere((item) => _effectiveServerId(item) == targetId);
    }
    // 2. Dự phòng nếu ID gốc khác ID mới
    if (existingIdx < 0 && origId.isNotEmpty) {
      existingIdx = servers.indexWhere((item) => _effectiveServerId(item) == origId);
    }
    // 3. Dự phòng khi sửa bản ghi cũ chưa lưu ID và vừa đổi IP/Port
    if (existingIdx < 0 && isEditing && origIp.isNotEmpty) {
      existingIdx = servers.indexWhere(
        (item) =>
            item['server_ip']?.toString().trim() == origIp &&
            (originalSshPort == null || item['ssh_port']?.toString().trim() == originalSshPort.toString()),
      );
    }
    // 4. Chỉ ghép theo (IP, SSH Port, SSH User) khi thêm mới (không ghi đè nhầm dòng khác khi đang sửa)
    if (existingIdx < 0 && !isEditing) {
      existingIdx = servers.indexWhere(
        (item) =>
            item['server_ip']?.toString().trim() == server.serverIp.trim() &&
            item['ssh_port']?.toString().trim() == server.sshPort.toString() &&
            item['ssh_user']?.toString().trim() == server.sshUser.trim(),
      );
    }

    if (existingIdx >= 0) {
      servers[existingIdx] = server.toJson();
    } else {
      servers.add(server.toJson());
    }

    final activeId = cfg['active_server_id']?.toString() ?? '';
    final isActive = server.isSelected ||
        (activeId.isNotEmpty &&
            activeId != 'local' &&
            (activeId == server.id || (origId.isNotEmpty && activeId == origId) || activeId == server.serverIp));

    if (isActive) {
      cfg['active_server_id'] = server.id;
      cfg['server_ip'] = server.serverIp;
      cfg['ssh_user'] = server.sshUser;
      cfg['ssh_pass'] = server.sshPass;
      cfg['ssh_port'] = server.sshPort;
      cfg['ai_model'] = server.aiModel;
      cfg['remote_work_dir'] = server.remoteWorkDir;
      cfg['api_port'] = server.apiPort;
      cfg['secret_token'] = server.secretToken;
    }

    final currentActiveId = cfg['active_server_id']?.toString() ?? '';
    for (int i = 0; i < servers.length; i++) {
      final sId = _effectiveServerId(servers[i]);
      final sIp = servers[i]['server_ip']?.toString();
      final isAct = (currentActiveId.isNotEmpty && currentActiveId != 'local') &&
          (sId == currentActiveId || (sId.isEmpty && sIp == currentActiveId));
      servers[i]['is_selected'] = isAct;
      servers[i]['set_active'] = isAct;
    }

    cfg['servers'] = servers;
    return await saveConfig(cfg);
  }

  Future<bool> selectServer(ServerModel server) async {
    final cfg = await loadConfig();
    final rawServers = _extractServersList(cfg);
    final isLocal = (server.id == 'local' || server.serverIp == '127.0.0.1' || server.serverIp == 'localhost');

    final updatedServers = <Map<String, dynamic>>[];
    for (final item in rawServers) {
      final m = Map<String, dynamic>.from(item);
      final isSel = !isLocal && (m['id'] == server.id || m['server_ip'] == server.serverIp);
      m['is_selected'] = isSel;
      m['set_active'] = isSel;
      updatedServers.add(m);
    }

    cfg['servers'] = updatedServers;
    if (isLocal) {
      cfg['active_server_id'] = 'local';
      cfg['server_ip'] = '127.0.0.1';
    } else {
      cfg['active_server_id'] = server.id;
      cfg['server_ip'] = server.serverIp;
      cfg['ssh_user'] = server.sshUser;
      cfg['ssh_pass'] = server.sshPass;
      cfg['ssh_port'] = server.sshPort;
      cfg['ai_model'] = server.aiModel;
      cfg['remote_work_dir'] = server.remoteWorkDir;
      cfg['api_port'] = server.apiPort;
      cfg['secret_token'] = server.secretToken;
    }

    return await saveConfig(cfg);
  }

  Future<bool> deleteServer(String serverIdOrIp) async {
    final cleanId = serverIdOrIp.trim();
    if (cleanId.isEmpty || cleanId == 'local' || cleanId == '127.0.0.1' || cleanId == 'localhost') {
      return false;
    }
    final cfg = await loadConfig();
    final servers = _extractServersList(cfg);

    final hasIdMatch = servers.any((item) => _effectiveServerId(item) == cleanId);
    servers.removeWhere((item) {
      final id = _effectiveServerId(item);
      final ip = item['server_ip']?.toString().trim() ?? '';
      if (hasIdMatch) return id == cleanId;
      return ip.isNotEmpty && ip == cleanId;
    });

    cfg['servers'] = servers;
    cfg['legacy_servers_migrated'] = true;
    if (cfg['active_server_id'] == serverIdOrIp || cfg['server_ip'] == serverIdOrIp || servers.isEmpty) {
      cfg['active_server_id'] = 'local';
      cfg['server_ip'] = '127.0.0.1';
    }

    return await saveConfig(cfg, allowEmptyServers: true);
  }

  Future<String> exportServersJson({bool includeFullConfig = false}) async {
    final filePath = await _resolveConfigPath();
    final file = File(filePath);
    if (file.existsSync()) {
      return await file.readAsString();
    }
    await loadConfig();
    if (file.existsSync()) {
      return await file.readAsString();
    }
    return '{}';
  }

  Future<int> importServersJson(String jsonStr, {bool overwrite = false}) async {
    final dynamic parsed = jsonDecode(jsonStr);

    // Neu import nguyen file config.json (chua _encrypted_vault hoac cac key enc:)
    if (parsed is Map<String, dynamic> || parsed is Map) {
      final map = Map<String, dynamic>.from(parsed as Map);
      if (map.containsKey('_encrypted_vault') ||
          (map.containsKey('servers') && map['servers'] is String && (map['servers'] as String).startsWith('enc:')) ||
          (map.containsKey('server_ip') && map['server_ip'] is String && (map['server_ip'] as String).startsWith('enc:'))) {
        final filePath = await _resolveConfigPath();
        final file = File(filePath);
        if (!file.parent.existsSync()) {
          file.parent.createSync(recursive: true);
        }
        await file.writeAsString(const JsonEncoder.withIndent('  ').convert(map));
        _cachedConfig = {};
        final reloaded = await loadConfig();
        final servers = _extractServersList(reloaded);
        return servers.length;
      }
    }

    List<dynamic> incomingServers = [];

    if (parsed is List) {
      incomingServers = parsed;
    } else if (parsed is Map) {
      if (parsed['servers'] is List) {
        incomingServers = parsed['servers'] as List;
      } else if (parsed['server_ip'] != null) {
        incomingServers = [parsed];
      }
    }

    if (incomingServers.isEmpty) {
      throw const FormatException('Không tìm thấy danh sách máy chủ hợp lệ trong dữ liệu JSON.');
    }

    final cfg = await loadConfig();
    final currentServers = overwrite ? <Map<String, dynamic>>[] : _extractServersList(cfg);

    int importedCount = 0;
    for (final raw in incomingServers) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);

      final cleaned = <String, dynamic>{};
      for (final e in item.entries) {
        final k = e.key.toString();
        final v = e.value;
        if (v is String && v.startsWith('enc:')) {
          cleaned[k] = _enc.decryptValue(v);
        } else {
          cleaned[k] = v;
        }
      }

      final s = ServerModel.fromJson(cleaned);
      final idx = currentServers.indexWhere((existing) =>
          (s.id.isNotEmpty && existing['id'] == s.id) ||
          (s.serverIp.isNotEmpty &&
              existing['server_ip'] == s.serverIp &&
              existing['ssh_port']?.toString() == s.sshPort.toString()));

      if (idx >= 0) {
        currentServers[idx] = s.toJson();
      } else {
        currentServers.add(s.toJson());
      }
      importedCount++;
    }

    cfg['servers'] = currentServers;
    await saveConfig(cfg);
    return importedCount;
  }
}
