import Foundation
import Observation

// Incoming invitations belong to a user, not to the currently connected repository.
struct ReceivedInvitation: Decodable, Equatable, Identifiable, Sendable {
  struct Repository: Decodable, Equatable, Sendable {
    let full_name: String
  }
  let id: Int64
  let repository: Repository
  let inviter: GitHubMember?
  let invitee: GitHubMember?
  let permissions: String?
  var path: String { repository.full_name }
}

enum InvitationDecision: String, Sendable { case accept = "PATCH", decline = "DELETE" }

extension MemberService {
  func received(by account: GitHubMember, token: String) async throws -> [ReceivedInvitation] {
    let rows = try await pages("user/repository_invitations", token: token, as: ReceivedInvitation.self)
    var seen = Set<Int64>()
    return rows.filter {
      $0.id > 0 && ($0.invitee == nil || $0.invitee?.id == account.id)
        && (try? GitHubRepository($0.path)) != nil && seen.insert($0.id).inserted
    }
  }

  func respond(to invitation: ReceivedInvitation, decision: InvitationDecision, token: String) async throws {
    guard invitation.id > 0 else { throw Issue(L("邀请编号无效。")) }
    _ = try await request("user/repository_invitations/\(invitation.id)", token: token,
      method: decision.rawValue, accepting: [204])
  }
}

@MainActor @Observable final class InvitationInbox {
  private struct Source: Equatable {
    let viewer: GitHubMember
    let repository: String?
  }

  private let service: MemberService
  private let poll: Duration
  private var source: Source?
  private(set) var generation = UUID()
  private(set) var items = [ReceivedInvitation]()
  private(set) var refreshing = false
  private(set) var responding: Int64?
  private(set) var error: String?
  private(set) var response: (decision: InvitationDecision, path: String)?
  func clearResult() { response = nil }
  var viewer: GitHubMember? { source?.viewer }

  init(service: MemberService, poll: Duration) {
    self.service = service
    self.poll = poll
  }

  func configure(_ profile: CollaborationProfile) {
    let next: Source?
    let directory = profile.directory ?? profile.otherDirectories?.first
    if let account = profile.invitationAccount,
      directory == nil || directory?.viewer.id == account.id {
      next = Source(viewer: account, repository: nil)
    } else {
      next = directory.map { Source(viewer: $0.viewer, repository: $0.path) }
    }
    guard source != next else { return }
    source = next
    generation = UUID()
    items = []
    error = nil
    response = nil
    refreshing = false
    responding = nil
  }

  // The owning view cancels this task on logout, account changes and window close.
  func monitor() async {
    let current = generation
    while source != nil && current == generation && !Task.isCancelled {
      await refresh()
      do { try await Task.sleep(for: poll) } catch { return }
    }
  }

  private func credential(_ source: Source) async throws -> String {
    let secrets = source.repository == nil ? service.invitationSecrets : service.secrets
    let key = source.repository ?? String(source.viewer.id)
    let saved: String?
    do { saved = try await Task.detached { try secrets.read(key) }.value }
    catch { throw Issue(L("无法从本机钥匙串读取 GitHub 令牌。")) }
    guard let saved else { throw Issue(L("请先验证 GitHub 身份。")) }
    return saved
  }

  func refresh() async {
    guard let source, !refreshing, responding == nil else { return }
    let current = generation
    refreshing = true
    defer { if current == generation { refreshing = false } }
    do {
      let token = try await credential(source)
      let list = try await service.received(by: source.viewer, token: token)
      guard current == generation, !Task.isCancelled else { return }
      items = list
      error = nil
    } catch {
      // Offline checks must not silently dismiss known invitations.
      guard current == generation, !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }

  func respond(_ decision: InvitationDecision, to invite: ReceivedInvitation) async {
    guard let source, responding == nil else { return }
    guard items.contains(invite) else {
      error = L("邀请已变更或失效，请检查最新列表。")
      return
    }
    // Invalidate an older in-flight poll so it cannot put a handled invitation back.
    let current = UUID()
    generation = current
    refreshing = false
    responding = invite.id
    response = nil
    error = nil
    defer { if current == generation { responding = nil } }
    do {
      let token = try await credential(source)
      guard try await service.viewer(token: token).id == source.viewer.id else {
        throw Issue(L("GitHub 账号已变更，请重新验证。"))
      }
      let list = try await service.received(by: source.viewer, token: token)
      guard generation == current, !Task.isCancelled else { return }
      items = list
      guard list.contains(invite) else { throw Issue(L("邀请已变更或失效，请检查最新列表。")) }
      try await service.respond(to: invite, decision: decision, token: token)
      guard generation == current else { return }
      items.removeAll { $0.id == invite.id }
      response = (decision, invite.path)
    } catch {
      guard generation == current else { return }
      self.error = error.localizedDescription
    }
  }
}

extension Store {
  var awaitingConnection: [String] {
    guard let id = inbox.viewer?.id else { return [] }
    let known = Set(connections.compactMap { $0.repository?.path.lowercased() })
    return (profile.joinedRepositories?[String(id)] ?? []).filter {
      !known.contains($0.lowercased()) && (try? GitHubRepository($0)) != nil
    }
  }

  func respondToInvitation(_ decision: InvitationDecision, to invite: ReceivedInvitation) async {
    guard let user = inbox.viewer, inbox.responding == nil else { return }
    await inbox.respond(decision, to: invite)
    guard decision == .accept, inbox.viewer == user, inbox.response?.decision == .accept,
      inbox.response?.path == invite.path, inbox.error == nil,
      !connections.contains(where: { $0.repository?.path.lowercased() == invite.path.lowercased() })
    else { return }
    var updated = profile
    var joined = updated.joinedRepositories ?? [:]
    let key = String(user.id)
    let existing = joined[key]?.first { $0.lowercased() == invite.path.lowercased() }
    if existing == nil {
      joined[key, default: []].append(invite.path)
      updated.joinedRepositories = joined
      profile = updated
      do { try updated.save(to: root) } catch { self.error = error.localizedDescription }
    }
    if case .receivedInvitations = panel, !Task.isCancelled {
      panel = .sync(.join(existing ?? invite.path))
    }
  }

  func loadInvitation(_ path: String, password: String) async throws {
    guard let viewer = inbox.viewer, awaitingConnection.contains(path) else {
      throw Issue(L("邀请已变更或失效，请检查最新列表。"))
    }
    guard password.clean.utf16.count >= 12 else { throw Issue(L("请输入至少 12 个字符的加密口令。")) }
    let service = syncService, root = root
    let (address, remote) = try await Task.detached {
      try service.invitedSnapshot(root: root, path: path, password: password)
    }.value
    try Task.checkCancellation()
    guard inbox.viewer == viewer, awaitingConnection.contains(path) else {
      throw Issue(L("邀请已变更或失效，请检查最新列表。"))
    }
    // An invitation may only add an existing snapshot. Never initialize or publish a local story.
    let checked = try query("preview", ["content": remote.content])
    try await enableSync(SyncInfo(address: address, needsPull: true), password: password,
      accepting: RemoteVersion(head: remote.head, content: checked))
    if let info = connection(address), let first = workspace?.repos.first(where: { info.shares($0.storyID) }) {
      select(first.id)
      page = .board
    }
  }

  // Allow first-time invitees to authenticate without having repository access yet.
  func verifyInvitationAccount(token: String) async throws {
    let token = token.clean
    let account = try await memberService.viewer(token: token)
    if let viewer = verifiedViewer, account.id != viewer.id {
      throw Issue(L("请使用 %1$@ 的邀请令牌。", viewer.label))
    }
    _ = try await memberService.received(by: account, token: token)
    try Task.checkCancellation()
    guard profile.invitationAccount == nil, verifiedViewer == nil || verifiedViewer?.id == account.id
    else { throw Issue(L("GitHub 账号已变更，请重新验证。")) }
    var next = profile
    next.invitationAccount = account
    do { try memberService.invitationSecrets.write(token, for: String(account.id)) }
    catch { throw Issue(L("无法在本机钥匙串保存 GitHub 令牌。")) }
    do { try next.save(to: root) }
    catch {
      try? memberService.invitationSecrets.remove(String(account.id))
      throw error
    }
    profile = next
  }

  func removeInvitationAccount() throws {
    guard let account = profile.invitationAccount else { return }
    var next = profile
    next.invitationAccount = nil
    do { try memberService.invitationSecrets.remove(String(account.id)) }
    catch { throw Issue(L("无法移除本机钥匙串中的 GitHub 令牌。")) }
    profile = next
    try next.save(to: root)
  }
}
