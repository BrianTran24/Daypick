import '../../core/json.dart';

/// A signature (display name) is 1 to 40 characters, with no control or format characters.
bool signatureOK(dynamic s) =>
    isText(s) &&
    (s as String).trim() == s &&
    s.length <= 40 &&
    !RegExp(r'[\p{Cc}\p{Cf}]', unicode: true).hasMatch(s);
