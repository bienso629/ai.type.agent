import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tadu_cloud_ai_agent_mobile/core/services/api_service.dart';
import 'package:tadu_cloud_ai_agent_mobile/models/server_model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory scopeDir;
  late Directory externalDir;
  late ApiService api;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = ApiService();
    scopeDir = Directory.systemTemp.createTempSync('agent_coder_scope_');
    externalDir = Directory.systemTemp.createTempSync('agent_coder_src_');
  });

  tearDown(() {
    if (scopeDir.existsSync()) scopeDir.deleteSync(recursive: true);
    if (externalDir.existsSync()) externalDir.deleteSync(recursive: true);
  });

  test('Local mode dung truc tiep sourcePath, khong tao uploads/', () async {
    final content = Uint8List.fromList(utf8.encode('hello direct local'));
    final srcFile = File(p.join(externalDir.path, 'direct note.txt'))
      ..writeAsBytesSync(content);

    double? reportedProgress;
    final res = await api.uploadFile(
      fileName: 'direct note.txt',
      bytes: content,
      targetDir: scopeDir.path,
      sourcePath: srcFile.path,
      onProgress: (_, _, progress) => reportedProgress = progress,
    );

    expect(res['status'], 'success');
    expect(res['direct_local'], isTrue);
    expect(res['local_path'], srcFile.path);
    expect(res['remote_path'], srcFile.path);
    expect(res['size'], content.length);
    expect(reportedProgress, 1.0);
    expect(Directory(p.join(scopeDir.path, 'uploads')).existsSync(), isFalse);
  });

  test('Local mode voi serverIp localhost van doc truc tiep sourcePath', () async {
    final content = Uint8List.fromList(utf8.encode('localhost data'));
    final srcFile = File(p.join(externalDir.path, 'local.log'))
      ..writeAsBytesSync(content);
    final localServer = ServerModel(
      id: 'local-1',
      name: 'My Box',
      serverIp: 'localhost',
    );

    final res = await api.uploadFile(
      fileName: 'local.log',
      bytes: content,
      targetDir: scopeDir.path,
      sourcePath: srcFile.path,
      server: localServer,
    );

    expect(res['status'], 'success');
    expect(res['direct_local'], isTrue);
    expect(res['local_path'], srcFile.path);
    expect(Directory(p.join(scopeDir.path, 'uploads')).existsSync(), isFalse);
  });

  test('Local mode khong co sourcePath van fallback ghi vao uploads/', () async {
    final content = Uint8List.fromList(utf8.encode('memory only bytes'));

    final res = await api.uploadFile(
      fileName: 'pasted note.txt',
      bytes: content,
      targetDir: scopeDir.path,
    );

    expect(res['status'], 'success');
    expect(res['direct_local'], isNot(isTrue));
    final savedPath = res['local_path']?.toString() ?? '';
    expect(savedPath, p.join(scopeDir.path, 'uploads', 'pasted_note.txt'));
    expect(File(savedPath).readAsBytesSync(), content);
  });

  test('Local mode sourcePath khong ton tai thi fallback ghi vao uploads/', () async {
    final content = Uint8List.fromList(utf8.encode('missing source fallback'));
    final missingPath = p.join(externalDir.path, 'khong_ton_tai.txt');

    final res = await api.uploadFile(
      fileName: 'missing.txt',
      bytes: content,
      targetDir: scopeDir.path,
      sourcePath: missingPath,
    );

    expect(res['status'], 'success');
    expect(res['direct_local'], isNot(isTrue));
    final savedPath = res['local_path']?.toString() ?? '';
    expect(savedPath, p.join(scopeDir.path, 'uploads', 'missing.txt'));
    expect(File(savedPath).readAsBytesSync(), content);
  });
}
