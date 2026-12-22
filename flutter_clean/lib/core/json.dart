// Helpers for workspace data. Workspace data is kept as plain JSON maps so fields written by the
// Mac app that this app doesn't know about are preserved on every save and merge.
import 'dart:convert';

import 'errors.dart';

typedef Json = Map<String, dynamic>;

/// The largest integer every app (Swift, JavaScript, Dart) reads exactly.
const maxSafeInt = 9007199254740991;
const _outOfRange = 'A value is outside the compatible range. Nothing was changed.';

bool isInt(dynamic v) => v is int ? v.abs() <= maxSafeInt : false;
bool isNum(dynamic v) => v is num && v.isFinite;

/// A non-blank string.
bool isText(dynamic s) => s is String && s.trim().isNotEmpty;

/// A list of distinct non-blank strings.
bool isUniqueText(dynamic a) => a is List && a.every(isText) && a.toSet().length == a.length;

/// Deep structural equality, treating 1 and 1.0 as the same number.
bool same(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a is Map) {
    if (b is! Map || a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !same(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List) {
    if (b is! List || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

dynamic deepCopy(dynamic v) {
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key as String: deepCopy(e.value)};
  if (v is List) return [for (final x in v) deepCopy(x)];
  return v;
}

/// JSON integers that arrive as 3.0 are turned back into 3 so integer checks behave like the other apps.
dynamic normalizeNumbers(dynamic v) {
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key as String: normalizeNumbers(e.value)};
  if (v is List) return [for (final x in v) normalizeNumbers(x)];
  if (v is double) {
    check(v.isFinite, _outOfRange);
    if (v == v.truncateToDouble() && v.abs() <= maxSafeInt) return v.toInt();
  }
  if (v is int) check(v.abs() <= maxSafeInt, _outOfRange);
  return v;
}

dynamic decodeJson(String s) => normalizeNumbers(jsonDecode(s));
