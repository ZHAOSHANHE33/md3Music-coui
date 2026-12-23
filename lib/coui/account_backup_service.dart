import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/kugou_api/kugou_api_client.dart';

/// 登录信息导入导出服务（COUI fork 附加能力）。
///
/// 解决「卸载官方版 → 装自编译版」签名不同导致的重复登录问题：
/// 在卸载前导出一次，装好后导入即可恢复账号、VIP token 与设备身份。
///
/// 注意：导出的 JSON 含明文登录凭据，请妥善保管，不要分享给他人。
class AccountBackupService {
  AccountBackupService._();

  static const String schema = 'md3music-account-backup';
  static const int version = 1;
  static const FlutterSecureStorage _secure = FlutterSecureStorage();

  /// 导出当前全部登录凭据与设备身份。
  static Future<Map<String, dynamic>> exportData() async {
    final prefs = await SharedPreferences.getInstance();
    final prefsMap = <String, dynamic>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith('kugou_')) continue;
      final value = prefs.get(key);
      if (value != null) prefsMap[key] = value;
    }

    final userIds = <String>{};
    final current = prefs.getString('kugou_current_userid');
    if (current != null && current.isNotEmpty) userIds.add(current);
    for (final key in prefs.getKeys()) {
      if (key.startsWith('kugou_userid_')) {
        final uid = key.substring('kugou_userid_'.length);
        if (uid.isNotEmpty) userIds.add(uid);
      }
    }
    final accountsRaw = prefs.getString('kugou_accounts');
    if (accountsRaw != null) {
      try {
        final decoded = jsonDecode(accountsRaw);
        if (decoded is List) {
          for (final item in decoded) {
            final uid = item is Map ? item['userid']?.toString() : null;
            if (uid != null && uid.isNotEmpty) userIds.add(uid);
          }
        }
      } catch (_) {}
    }

    final secureMap = <String, String>{};
    for (final uid in userIds) {
      for (final suffix in ['token', 'vip_token']) {
        final key = 'kugou_${suffix}_$uid';
        final value = await _secure.read(key: key);
        if (value != null && value.isNotEmpty) secureMap[key] = value;
      }
    }

    String? deviceInfoRaw;
    try {
      final dirs = <Directory>[
        await getApplicationSupportDirectory(),
        await getApplicationDocumentsDirectory(),
      ];
      for (final dir in dirs) {
        for (final candidate in [
          File('${dir.path}/device_info.json'),
          File('${dir.path}/kugou/device_info.json'),
          File('${dir.path}/kugou_api_server/device_info.json'),
        ]) {
          if (await candidate.exists()) {
            deviceInfoRaw = await candidate.readAsString();
            break;
          }
        }
        if (deviceInfoRaw != null) break;
      }
    } catch (_) {}

    return {
      'schema': schema,
      'version': version,
      'exportedAt': DateTime.now().toIso8601String(),
      'prefs': prefsMap,
      'secure': secureMap,
      if (deviceInfoRaw != null) 'deviceInfo': deviceInfoRaw,
    };
  }

  static String encode(Map<String, dynamic> data) =>
      const JsonEncoder.withIndent('  ').convert(data);

  /// 校验并解析备份文本。
  static Map<String, dynamic> decode(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('备份文件格式不正确');
    }
    if (decoded['schema'] != schema) {
      throw const FormatException('不是 MD3Music 登录备份文件');
    }
    final v = decoded['version'];
    if (v is! int || v > version) {
      throw const FormatException('备份版本不受支持');
    }
    if (decoded['prefs'] is! Map || decoded['secure'] is! Map) {
      throw const FormatException('备份内容缺失');
    }
    return decoded;
  }

  /// 导入备份并立即恢复当前登录态。
  static Future<void> importData(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    final prefsMap = (data['prefs'] as Map).cast<String, dynamic>();
    for (final entry in prefsMap.entries) {
      final key = entry.key;
      if (!key.startsWith('kugou_')) continue;
      final value = entry.value;
      if (value is String) {
        await prefs.setString(key, value);
      } else if (value is bool) {
        await prefs.setBool(key, value);
      } else if (value is int) {
        await prefs.setInt(key, value);
      }
    }

    final secureMap = (data['secure'] as Map).cast<String, String>();
    for (final entry in secureMap.entries) {
      await _secure.write(key: entry.key, value: entry.value);
    }

    final deviceInfoRaw = data['deviceInfo']?.toString();
    if (deviceInfoRaw != null && deviceInfoRaw.isNotEmpty) {
      try {
        final dirs = <Directory>[
          await getApplicationSupportDirectory(),
          await getApplicationDocumentsDirectory(),
        ];
        for (final dir in dirs) {
          final target = File('${dir.path}/device_info.json');
          if (target.parent.existsSync()) {
            await target.writeAsString(deviceInfoRaw);
            break;
          }
        }
      } catch (_) {}
    }

    // 恢复内存中的当前账号凭证（内部会等待 _ensureInitialized，避免竞态）。
    final uid = prefs.getString('kugou_current_userid');
    if (uid != null && uid.isNotEmpty) {
      final token = await _secure.read(key: 'kugou_token_$uid');
      if (token != null && token.isNotEmpty) {
        final vipToken = await _secure.read(key: 'kugou_vip_token_$uid');
        await KugouApiClient().setLoginCookies(
              token,
              uid,
              vipToken: (vipToken != null && vipToken.isNotEmpty) ? vipToken : null,
            );
      }
    }
  }
}
