import Foundation

/// One instance per three-way merge. A tied timestamp resolves to the repository.
final class WorkspaceMerge {
  typealias Value = OrderedJSON
  private var localWins = 0, remoteWins = 0, ties = 0
  private var conflict: Issue {
    Issue(L("Incompatible changes to stories or branches can’t be merged automatically. Both copies have been kept."))
  }

  // A deadline, placement or assignment must never be split between devices.
  private static let groups = [
    ("title", ["title"]), ("notes", ["notes"]), ("priority", ["priority"]),
    ("assignee", ["assignee", "additionalAssignees"]), ("tags", ["tags"]),
    ("deadline", ["day", "due"]), ("position", ["status", "rank"]),
  ]

  static func stamp(_ branch: inout Value, previous: Value, now: Int64) {
    var pending = previous["tasks"].rows.byID
    let old = previous["taskEdits"].members
    var edits = Dictionary(uniqueKeysWithValues: old.map { ($0.key, $0.value) })
    var order = old.map(\.key)
    let time = Value.number(String(now))
    func set(_ id: String, _ clocks: Value) {
      if edits.updateValue(clocks, forKey: id) == nil { order.append(id) }
    }
    for task in branch["tasks"].rows {
      guard let prior = pending.removeValue(forKey: task.id) else {
        set(task.id, ["added": time])
        continue
      }
      var clocks = edits[task.id] ?? [:]
      for (field, keys) in groups where keys.contains(where: { prior[$0] != task[$0] }) {
        clocks[field] = time
      }
      if !clocks.members.isEmpty { set(task.id, clocks) }
    }
    for prior in previous["tasks"].rows where pending[prior.id] != nil {
      set(prior.id, ["removed": time])
    }
    if !order.isEmpty {
      branch["taskEdits"] = .object(order.compactMap { id in edits[id].map { .init(key: id, value: $0) } })
    }
  }

  private func timestamp(_ value: Value) throws -> Int {
    if value == .missing { return 0 }
    guard value.positiveTime, let n = value.integer else { throw Issue(L("Merge stopped due to an invalid timestamp.")) }
    return n
  }

  private func localIsNewer(_ a: Int, _ b: Int) throws -> Bool {
    guard a > 0 && b > 0 else {
      throw Issue(L("Missing timestamps prevent determining the latest edit. Both copies have been kept."))
    }
    if a == b { ties += 1 } else if a > b { localWins += 1 } else { remoteWins += 1 }
    return a > b
  }

  private typealias Resolver = (Value, Value, Value) throws -> Value
  private func combine(_ base: [Value], _ local: [Value], _ remote: [Value],
    resolve: Resolver? = nil) throws -> [Value] {
    let b = base.byID, l = local.byID, r = remote.byID
    var result = [Value]()
    var seen = Set<String>()
    for row in remote + local where seen.insert(row.id).inserted {
      let old = b[row.id], mine = l[row.id], theirs = r[row.id]
      if old == mine || mine == theirs {
        if let theirs { result.append(theirs) }
      } else if old == theirs {
        if let mine { result.append(mine) }
      } else if let resolve, let old, let mine, let theirs {
        result.append(try resolve(old, mine, theirs))
      } else { throw conflict }
    }
    return result
  }

  private func winner(_ b: Value, _ l: Value, _ r: Value, _ field: String) throws -> Value {
    let key = field + "ChangedAt"
    if l[field] == b[field] && l[key] == b[key] { return r }
    if r[field] == b[field] && r[key] == b[key] { return l }
    let a = try timestamp(l[key]), c = try timestamp(r[key])
    if l[field] == r[field] { return a > c ? l : r }
    return try localIsNewer(l[key] != b[key] ? a : 0, r[key] != b[key] ? c : 0) ? l : r
  }

  private func mergeBranch(_ before: Value, _ mine: Value, _ theirs: Value) throws -> Value {
    var result = theirs
    for key in mine.members.map(\.key) where key != "tasks" && key != "taskEdits" {
      if before[key] == mine[key] { continue }
      guard before[key] == theirs[key] || mine[key] == theirs[key] else { throw conflict }
      result[key] = mine[key]
    }
    let b = before["tasks"].rows.byID, l = mine["tasks"].rows.byID, r = theirs["tasks"].rows.byID
    func clocks(_ branch: Value) -> [String: Value] {
      Dictionary(uniqueKeysWithValues: branch["taskEdits"].members.map { ($0.key, $0.value) })
    }
    let original = clocks(before), local = clocks(mine), remote = clocks(theirs)
    // New tasks precede the original order, including tasks restored after deletion.
    var ids = (theirs["tasks"].rows + mine["tasks"].rows).map(\.id).filter { b[$0] == nil }
    ids += before["tasks"].rows.map(\.id)
    ids += (theirs["taskEdits"].members + mine["taskEdits"].members).map(\.key)
    var seen = Set<String>(), tasks = [Value](), times = [Value.Member]()
    func save(_ id: String, _ value: Value) {
      if !value.members.isEmpty { times.append(.init(key: id, value: value)) }
    }
    for id in ids where seen.insert(id).inserted {
      let old = b[id], left = l[id], right = r[id]
      let prior = original[id] ?? [:], a = local[id] ?? [:], c = remote[id] ?? [:]
      guard let left, let right else {
        let removed = try max(left == nil ? timestamp(a["removed"]) : 0,
          right == nil ? timestamp(c["removed"]) : 0)
        if let live = left ?? right {
          let saved = left == nil ? c : a
          var keep = old == nil
          if let old, old != live || prior != saved {
            var latest = 0
            for (field, _) in Self.groups where saved[field] != prior[field] {
              latest = max(latest, try timestamp(saved[field]))
            }
            keep = try left == nil ? !localIsNewer(removed, latest) : localIsNewer(latest, removed)
          }
          if keep {
            tasks.append(live)
            save(id, saved)
            continue
          }
        }
        if removed > 0 { save(id, ["removed": .number(String(removed))]) }
        continue
      }
      if old == nil && left != right { throw conflict }
      var task = right, merged = c
      for (field, keys) in Self.groups {
        let localTime = try timestamp(a[field]), remoteTime = try timestamp(c[field])
        guard let old, keys.contains(where: { old[$0] != left[$0] }) || a[field] != prior[field] else { continue }
        if keys.contains(where: { old[$0] != right[$0] }) || c[field] != prior[field] {
          if keys.contains(where: { left[$0] != right[$0] }) {
            guard try localIsNewer(a[field] != prior[field] ? localTime : 0,
              c[field] != prior[field] ? remoteTime : 0) else { continue }
          } else if localTime <= remoteTime { continue }
        }
        for key in keys { task[key] = left[key] }
        if localTime > 0 { merged[field] = a[field] }
      }
      tasks.append(task)
      save(id, merged)
    }
    result["tasks"] = .array(tasks)
    result["taskEdits"] = times.isEmpty ? .missing : .object(times)
    return result
  }

  private func mergeLine(_ b: Value, _ l: Value, _ r: Value) throws -> Value {
    var line = try winner(b, l, r, "lineName")
    let presetKeys = Set((r["tagPresets"].members + l["tagPresets"].members).map(\.key))
    for key in presetKeys.sorted() {
      line["tagPresets"][key] = try winner(b["tagPresets"][key], l["tagPresets"][key], r["tagPresets"][key], "tag")
    }
    let order = try winner(b, l, r, "columnOrder")
    if order["columnOrder"] != .missing {
      line["columnOrder"] = order["columnOrder"]
      line["columnOrderChangedAt"] = order["columnOrderChangedAt"]
    }
    if [b, l, r].contains(where: { $0["columns"] != .missing }) {
      let defaults = try Value(encoding: BoardColumn.defaults).rows
      func columns(_ line: Value) -> [Value] {
        line["columns"] == .missing ? defaults : line["columns"].rows
      }
      line["columns"] = .array(try combine(columns(b), columns(l), columns(r)) { old, left, right in
        var column = right
        for key in ["name", "icon"] {
          let source = try self.winner(old, left, right, key)
          column[key] = source[key]
          column[key+"ChangedAt"] = source[key+"ChangedAt"]
        }
        return column
      })
    }
    line["branches"] = .array(try combine(b["branches"].rows, l["branches"].rows,
      r["branches"].rows, resolve: mergeBranch))
    for key in ["history", "events"] {
      line[key] = .array(try combine(b[key].rows, l[key].rows, r[key].rows))
    }
    return line
  }

  func merge(base: Value, local: Value, remote: Value) throws -> Value {
    // Resolve a story rename once, even if the other device created more lines.
    func stories(_ lines: [Value]) -> [Value] {
      var seen = Set<String>()
      return lines.compactMap { line in
        guard seen.insert(line.storyID).inserted else { return nil }
        return ["id": .string(line.storyID), "name": line["name"], "nameChangedAt": line["nameChangedAt"]]
      }
    }
    let b = try WorkspaceValidation.validate(base), l = try WorkspaceValidation.validate(local)
    let r = try WorkspaceValidation.validate(remote)
    let names = try combine(stories(b), stories(l), stories(r)) { try self.winner($0, $1, $2, "name") }.byID
    var lines = try combine(b, l, r, resolve: mergeLine)
    var ids = Set<String>()
    for i in lines.indices {
      guard let story = names[lines[i].storyID] else { throw conflict }
      lines[i]["name"] = story["name"]
      lines[i]["nameChangedAt"] = story["nameChangedAt"]
      var branches = Set<String>()
      for branch in lines[i]["branches"].rows.dropFirst() {
        guard ids.insert(branch.id).inserted, branches.insert(branch["name"].text ?? "").inserted else { throw conflict }
      }
      for archive in lines[i]["history"].rows where !ids.insert(archive.id).inserted { throw conflict }
    }
    try WorkspaceValidation.validate(.array(lines))
    return ["content": .string(Value.array(lines).json), "localWins": .number(String(localWins)),
      "remoteWins": .number(String(remoteWins)), "ties": .number(String(ties))]
  }
}
