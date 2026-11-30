import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tadu_cloud_ai_agent_mobile/core/services/local_config_service.dart';

void main() {
  group('LocalConfigService server update & duplicate handling', () {
    late Directory tempDir;
    late String tempConfigPath;
    final configService = LocalConfigService();

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('agent_coder_srv_test_');
      tempConfigPath = p.join(tempDir.path, 'config.json');
      configService.setCustomConfigPathForTesting(tempConfigPath);
    });

    tearDown(() async {
      configService.setCustomConfigPathForTesting(null);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('Cập nhật server đổi SSH Port và IP ghi đè đúng dòng, không đẻ thêm bản ghi trùng', () async {
      // Giả lập bản ghi cũ chưa có trường id (legacy config)
      await File(tempConfigPath).writeAsString(jsonEncode({
        'servers': [
          {
            'name': 'Tấn Ngọc Tax App',
            'server_ip': '103.154.177.135',
            'ssh_port': '22',
            'ssh_user': 'tanngoctax.vn',
            'ssh_pass': 'old_pass',
            'remote_work_dir': '/opt/ai_agent',
            'api_port': '8000',
            'agent_mode': 'systemd',
          },
        ],
      }));

      final loaded = await configService.getServers();
      expect(loaded.length, 1);
      final original = loaded.first;
      expect(original.id, isNotEmpty);

      final updated = original.copyWith(
        name: 'Tấn Ngọc Tax App (Updated)',
        serverIp: '103.154.177.200',
        sshPort: 7878,
        sshPass: 'new_secret_pass',
        remoteWorkDir: '/var/www/tax',
      );

      final ok = await configService.addOrUpdateServer(
        updated,
        originalId: original.id,
        originalIp: original.serverIp,
        originalSshPort: original.sshPort,
        isEditing: true,
      );
      expect(ok, isTrue);

      // Xóa cache để buộc đọc lại từ đĩa thật
      configService.setCustomConfigPathForTesting(tempConfigPath);
      final after = await configService.getServers();
      expect(after.length, 1);
      expect(after.first.id, original.id);
      expect(after.first.name, 'Tấn Ngọc Tax App (Updated)');
      expect(after.first.serverIp, '103.154.177.200');
      expect(after.first.sshPort, 7878);
      expect(after.first.sshPass, 'new_secret_pass');
      expect(after.first.remoteWorkDir, '/var/www/tax');
    });

    test('Khi có 2 máy chủ trùng IP & Port, sửa dòng 2 chỉ sửa dòng 2 và xóa dòng 2 chỉ xóa dòng 2', () async {
      await File(tempConfigPath).writeAsString(jsonEncode({
        'servers': [
          {
            'name': 'Tấn Ngọc Tax App',
            'server_ip': '103.154.177.135',
            'ssh_port': '7878',
            'ssh_user': 'tanngoctax.vn',
            'ssh_pass': 'pass_1',
            'remote_work_dir': '/opt/ai_agent',
          },
          {
            'name': 'Tấn Ngọc Tax App',
            'server_ip': '103.154.177.135',
            'ssh_port': '7878',
            'ssh_user': 'tanngoctax.vn',
            'ssh_pass': 'pass_2',
            'remote_work_dir': '/opt/ai_agent',
          },
        ],
      }));

      final loaded = await configService.getServers();
      expect(loaded.length, 2);
      expect(loaded[0].id, isNot(loaded[1].id));

      final editedSecond = loaded[1].copyWith(
        name: 'Tấn Ngọc Tax Staging',
        remoteWorkDir: '/srv/staging',
        sshPass: 'pass_2_updated',
      );

      final ok = await configService.addOrUpdateServer(
        editedSecond,
        originalId: loaded[1].id,
        originalIp: loaded[1].serverIp,
        originalSshPort: loaded[1].sshPort,
        isEditing: true,
      );
      expect(ok, isTrue);

      configService.setCustomConfigPathForTesting(tempConfigPath);
      final afterEdit = await configService.getServers();
      expect(afterEdit.length, 2);
      expect(afterEdit[0].name, 'Tấn Ngọc Tax App');
      expect(afterEdit[0].sshPass, 'pass_1');
      expect(afterEdit[1].name, 'Tấn Ngọc Tax Staging');
      expect(afterEdit[1].remoteWorkDir, '/srv/staging');
      expect(afterEdit[1].sshPass, 'pass_2_updated');

      // Xóa dòng thứ 2 không được xóa nhầm dòng 1 dù cùng IP
      final deleted = await configService.deleteServer(afterEdit[1].id);
      expect(deleted, isTrue);

      configService.setCustomConfigPathForTesting(tempConfigPath);
      final afterDelete = await configService.getServers();
      expect(afterDelete.length, 1);
      expect(afterDelete.first.id, afterEdit[0].id);

      // Xóa nốt dòng cuối cùng phải lưu được danh sách rỗng
      final deletedLast = await configService.deleteServer(afterDelete.first.id);
      expect(deletedLast, isTrue);
      configService.setCustomConfigPathForTesting(tempConfigPath);
      final afterDeleteAll = await configService.getServers();
      expect(afterDeleteAll, isEmpty);
    });
  });
}
