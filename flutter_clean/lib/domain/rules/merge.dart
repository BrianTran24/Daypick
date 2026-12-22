import '../../core/errors.dart';
import '../../core/json.dart';
import 'validation.dart';

class _Undefined {
  const _Undefined();
}

/// Marks a key that is missing on one side, which is not the same as a null value.
const _undefined = _Undefined();

/// Three-way merge of a story's lines. Keeps fields the app doesn't know about and resolves only
/// changes with an unambiguous common base. Throws an [AppError] on a conflict.
List mergeStory(dynamic base, dynamic local, dynamic remote) {
  Never conflict() => throw AppError(
      'Both sides made incompatible changes. Both copies were kept. Export a backup and review the conflicts.');

  bool isObject(dynamic v) => v is Map;

  dynamic combine(dynamic b, dynamic l, dynamic r, [String key = 'lines']) {
    if (same(l, b) || same(l, r)) return r;
    if (same(r, b)) return l;
    if (b == null || l == null || r == null || identical(b, _undefined) || identical(l, _undefined) || identical(r, _undefined)) {
      if (identical(b, _undefined) && [l, r].every(isObject)) {
        b = <String, dynamic>{};
      } else {
        conflict();
      }
    }
    if (b is List) {
      if (!['lines', 'branches', 'tasks', 'history', 'events', 'columns'].contains(key)) conflict();
      if (l is! List || r is! List) conflict();
      final maps = [b, l, r].map((a) => <dynamic, dynamic>{for (final x in a) (x as Map)['id']: x}).toList();
      final order = <dynamic>{...maps[2].keys, ...maps[1].keys};
      final out = [];
      for (final id in order) {
        final old = maps[0][id], left = maps[1][id], right = maps[2][id];
        if (old == null && left != null && right != null && !same(left, right)) conflict();
        dynamic merged;
        if (key == 'tasks' && old != null && left != null && right != null) {
          // Tasks merge per field group, so two people can edit different fields of one task.
          final o = Map<String, dynamic>.from(right as Map);
          for (final keys in taskFieldGroups.values) {
            bool diff(Map x, Map y) => keys.any((k) => !same(x[k], y[k]));
            if (!diff(left, old)) continue;
            if (diff(right, old) && diff(left, right)) conflict();
            for (final k in keys) {
              if ((left as Map).containsKey(k)) {
                o[k] = left[k];
              } else {
                o.remove(k);
              }
            }
          }
          merged = o;
        } else {
          merged = combine(old ?? _undefined, left ?? _undefined, right ?? _undefined, 'row');
        }
        if (!identical(merged, _undefined) && merged != null) out.add(merged);
      }
      return out;
    }
    if (b is! Map || l is! Map || r is! Map) {
      if (isInt(l) && isInt(r) && taskFieldGroups.containsKey(key)) return (l as int) > (r as int) ? l : r;
      conflict();
    }
    final out = <String, dynamic>{};
    for (final k in <String>{...r.keys.cast<String>(), ...l.keys.cast<String>()}) {
      final v = combine(
        b.containsKey(k) ? b[k] : _undefined,
        l.containsKey(k) ? l[k] : _undefined,
        r.containsKey(k) ? r[k] : _undefined,
        k,
      );
      if (!identical(v, _undefined)) out[k] = v;
    }
    return out;
  }

  return validate(combine(base, local, remote));
}
