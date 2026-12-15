import SwiftUI

struct RepositoryAvatar: View {
  let repository: GitHubRepository?
  var size: CGFloat = 25
  var hasUpdate = false
  var filtered = false

  var body: some View {
    Group {
      if let repository {
        AsyncImage(url: repository.avatarURL) { phase in
          if let avatar = phase.image {
            avatar.resizable().scaledToFill()
          } else {
            ZStack {
              Circle().fill(.tint.opacity(0.15))
              Text(repository.owner.prefix(1).uppercased())
                .font(.system(size: size * 0.53, weight: .semibold, design: .rounded))
                .foregroundStyle(.tint)
            }
          }
        }
      } else {
        Image(systemName: "person.crop.circle.fill")
          .resizable().scaledToFit()
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(.primary.opacity(0.8))
      }
    }
    .frame(width: size, height: size).clipShape(Circle())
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
