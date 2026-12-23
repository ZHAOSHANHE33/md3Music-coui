import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'account_backup_service.dart';
import 'coui_effects.dart';

/// 登录信息导入导出页：卸载重装前后迁移登录态，避免重复扫码。
class AccountBackupPage extends StatefulWidget {
  const AccountBackupPage({super.key});

  @override
  State<AccountBackupPage> createState() => _AccountBackupPageState();
}

class _AccountBackupPageState extends State<AccountBackupPage> {
  final _inputController = TextEditingController();
  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  Future<void> _export({required bool shareFile}) async {
    setState(() => _busy = true);
    try {
      final data = await AccountBackupService.exportData();
      final text = AccountBackupService.encode(data);
      final accountCount = (data['prefs'] as Map).keys
          .where((k) => k.toString().startsWith('kugou_userid_'))
          .length;
      if (shareFile) {
        await Share.shareXFiles(
          [XFile.fromData(Uint8List.fromList(utf8.encode(text)), name: 'md3music-account-backup.json', mimeType: 'application/json')],
          subject: 'MD3Music 登录备份',
        );
      } else {
        await Clipboard.setData(ClipboardData(text: text));
      }
      setState(() => _message = '已导出 $accountCount 个账号的登录信息'
          '${shareFile ? '（已调起系统分享）' : '（已复制到剪贴板）'}');
    } catch (e) {
      setState(() => _message = '导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final text = _inputController.text.trim();
    if (text.isEmpty) {
      setState(() => _message = '请先粘贴备份 JSON 内容');
      return;
    }
    setState(() => _busy = true);
    try {
      final data = AccountBackupService.decode(text);
      await AccountBackupService.importData(data);
      setState(() => _message = '导入成功，登录态已恢复');
    } catch (e) {
      setState(() => _message = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('登录信息导入导出')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          CouiGlassContainer(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('导出登录信息', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                const Text(
                  '在卸载旧版之前导出，包含酷狗登录 token、VIP token、多账号列表与设备身份。'
                  '备份文件含明文凭据，请妥善保管，不要发给他人。',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _busy ? null : () => _export(shareFile: false),
                        icon: const Icon(Icons.copy),
                        label: const Text('复制到剪贴板'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : () => _export(shareFile: true),
                        icon: const Icon(Icons.share),
                        label: const Text('保存 / 分享'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          CouiGlassContainer(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('导入登录信息', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                const Text('安装新版本后粘贴之前导出的 JSON，点击导入即可恢复登录态。', style: TextStyle(fontSize: 13)),
                const SizedBox(height: 12),
                TextField(
                  controller: _inputController,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    hintText: '在此粘贴 md3music-account-backup.json 的完整内容',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _import,
                    icon: const Icon(Icons.restore),
                    label: const Text('导入并恢复登录'),
                  ),
                ),
              ],
            ),
          ),
          if (_message != null) ...[
            const SizedBox(height: 16),
            CouiGlassContainer(
              padding: const EdgeInsets.all(12),
              child: Text(_message!, style: TextStyle(color: scheme.primary)),
            ),
          ],
        ],
      ),
    );
  }
}
