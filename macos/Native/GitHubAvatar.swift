import SwiftUI

struct GitHubAvatar: View {
  private let source: AvatarSource?
  private let initial: String
  private let memberID: Int64?
  private let size: CGFloat
  private let hasUpdate: Bool
  private let filtered: Bool

  init(member: GitHubMember, size: CGFloat) {
    source = AvatarSource(member: member)
    initial = member.login.prefix(1).uppercased()
    memberID = member.id
    self.size = size
    hasUpdate = false
    filtered = false
  }

  init(repository: GitHubRepository?, directory: MemberDirectory?, size: CGFloat = 25,
    hasUpdate: Bool = false, filtered: Bool = false) {
    source = repository.map { AvatarSource(repository: $0, directory: directory) }
    initial = repository?.owner.prefix(1).uppercased() ?? ""
    memberID = nil
    self.size = size
    self.hasUpdate = hasUpdate
    self.filtered = filtered
  }

  var body: some View {
    Group {
      if let source {
        let entry = AvatarCache.shared.entry(for: source)
        Group {
          if let image = entry.image {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
          } else {
            Text(initial)
              .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
              .foregroundStyle(memberID == nil ? Color.accentColor : .white)
              .frame(width: size, height: size)
              .background {
                if let id = memberID {
                  Color(hue: Double(id % 29) / 29, saturation: 0.58, brightness: 0.62)
                } else {
                  Color.accentColor.opacity(0.15)
                }
              }
          }
        }
        .task(id: ObjectIdentifier(entry)) { await AvatarCache.shared.load(entry) }
      } else {
        Image(systemName: "person.crop.circle.fill")
          .resizable().scaledToFit()
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(.primary.opacity(0.8))
      }
    }
    .frame(width: size, height: size).clipShape(Circle())
    .overlay {
      if memberID != nil { Circle().strokeBorder(.white.opacity(0.5), lineWidth: 0.8) }
    }
    .accessibilityHidden(memberID != nil)
    .overlay(alignment: .topTrailing) {
      if hasUpdate {
        Circle().fill(Color.red).frame(width: 8, height: 8)
          .overlay { Circle().stroke(.background, lineWidth: 1.5) }
          .offset(x: 2, y: -1).accessibilityHidden(true)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if filtered {
        Image(systemName: "line.3.horizontal.decrease.circle.fill")
          .font(.system(size: 12, weight: .bold))
          .symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
          .background(.background, in: Circle()).offset(x: 2, y: 2)
      }
    }
  }
}
