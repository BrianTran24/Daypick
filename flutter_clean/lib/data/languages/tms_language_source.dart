// Downloads published translations from the TMS. Nothing about the user is sent.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../../core/errors.dart';
import '../../domain/entities/language.dart';
import '../../domain/repositories/languages.dart';

const _sizeLimit = 4 * 1024 * 1024;

class TmsLanguageSource implements LanguageSource {
  TmsLanguageSource(String url, this.project, this.signers, [http.Client? client])
      : _api = '${url.replaceFirst(RegExp(r'/+$'), '')}/api/v1/projects/$project',
        _client = client ?? http.Client();

  final String project;

  /// Accepted Ed25519 public keys, base64.
  final List<String> signers;
  final String _api;
  final http.Client _client;

  @override
  Future<LanguageRelease?> latest() => _guard(() async {
        final body = await _get('$_api/latest');
        if (body == null) return null;
        final signed = jsonDecode(utf8.decode(body)) as Map;
        final payload = signed['payload'] as String;
        if (!await _signedByUs(utf8.encode(payload), base64.decode(signed['signature'] as String))) _refuse();
        final m = jsonDecode(payload) as Map;
        final number = m['release'] as int;
        if (m['project'] != project || number < 1) _refuse();
        return LanguageRelease(number, [
          for (final l in m['languages'] as List)
            if (isLanguageCode(l['code'])) LanguageOffer(l['code'] as String, l['name'] as String, sha256: l['sha256'] as String),
        ]);
      });

  @override
  Future<LanguagePack> download(LanguageRelease release, LanguageOffer offer) => _guard(() async {
        final body = await _get('$_api/releases/${release.number}/${offer.code}.json');
        if (body == null) _refuse();
        final hash = (await Sha256().hash(body)).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        if (hash != offer.sha256) _refuse();
        final pack = decodePack(utf8.decode(body));
        if (pack.code != offer.code || pack.release != release.number) _refuse();
        return pack;
      });

  Never _refuse() => throw const FormatException('unexpected data');

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (_) {
      throw AppError(Problem.languageDownloadFailed);
    }
  }

  /// The body, or null for 404.
  Future<Uint8List?> _get(String url) async {
    final res = await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200 || res.bodyBytes.length > _sizeLimit) _refuse();
    return res.bodyBytes;
  }

  Future<bool> _signedByUs(List<int> message, List<int> signature) async {
    for (final k in signers) {
      final publicKey = SimplePublicKey(base64.decode(k), type: KeyPairType.ed25519);
      if (await Ed25519().verify(message, signature: Signature(signature, publicKey: publicKey))) return true;
    }
    return false;
  }
}

/// Reads a language file as the TMS writes it: {"locale", "release", "strings"}.
LanguagePack decodePack(String json) {
  final m = jsonDecode(json) as Map;
  if (!isLanguageCode(m['locale'])) throw const FormatException('not a language file');
  return LanguagePack(m['locale'] as String, m['release'] as int, Map<String, String>.from(m['strings'] as Map));
}

String encodePack(LanguagePack p) => jsonEncode({'locale': p.code, 'release': p.release, 'strings': p.texts});
