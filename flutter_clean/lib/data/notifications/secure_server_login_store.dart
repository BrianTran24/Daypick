import 'dart:convert';

import '../../core/errors.dart';
import '../../domain/entities/notice.dart';
import '../../domain/repositories/notifications.dart';
import '../local/encrypted_workspace_store.dart';

/// Keeps the login in the system's secure store, never in the workspace, backups or GitHub.
class SecureServerLoginStore implements ServerLoginStore {
  const SecureServerLoginStore([this._vault = const SecureStorageKeyVault()]);
  final KeyVault _vault;
  static const _name = 'daypick.notifications.login';

  @override
  Future<ServerLogin?> load() async {
    final text = await _vault.read(_name);
    if (text == null || text.isEmpty) return null;
    final m = jsonDecode(text) as Map;
    return ServerLogin(Uri.parse(m['url'] as String), m['code'] as String);
  }

  @override
  Future<void> save(ServerLogin? login) async {
    try {
      await _vault.write(_name, login == null ? '' : jsonEncode({'url': '${login.url}', 'code': login.code}));
    } catch (_) {
      throw AppError(Problem.saveFailedCheckDiskSpaceAnd);
    }
  }
}
