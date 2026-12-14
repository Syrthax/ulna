import AppKit
import SwiftUI
import UlnaCore

/// Settings → GitHub: who is signed in, and a year of contributions drawn in Ulna's blues.
struct GitHubAccountCard: View {
    let account: GitHubAccountModel

    var body: some View {
        SettingsCard {
            switch account.state {
            case nil:
                Skeleton(lines: 3)
            case .noCLI:
                message("GitHub CLI not found", detail: "Install it with `brew install gh` to see your account here.", systemImage: "terminal")
            case .signedOut:
                VStack(alignment: .leading, spacing: 10) {
                    message("Not signed in", detail: "Sign in to see your profile and activity.", systemImage: "person.crop.circle.badge.questionmark")
                    Button("Sign In to GitHub…") { signIn() }.buttonStyle(.borderedProminent).ulnaHoverLift()
                }
            case .signedIn(let user):
                signedIn(user)
            }
        }
    }

    // MARK: - Signed in

    @ViewBuilder private func signedIn(_ user: GitHubUser) -> some View {
        let profile = account.profile.value
        HStack(alignment: .top, spacing: 12) {
            avatar(user)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile?.displayName ?? user.displayName).font(.headline)
                Text("@\(user.login)").font(.callout).foregroundStyle(.secondary)
                if let bio = profile?.bio {
                    Text(bio).font(.callout).lineLimit(3).padding(.top, 2)
                }
            }
            Spacer(minLength: 8)
            Button("View Profile") {
                if let url = profile?.profileURL ?? URL(string: "https://github.com/\(user.login)") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.bordered).ulnaHoverLift()
        }
        if let profile {
            details(profile)
            HStack(spacing: 10) {
                AccountStat(value: profile.publicRepos, label: "Repositories", systemImage: "book.closed")
                AccountStat(value: profile.followers, label: "Followers", systemImage: "person.2")
                AccountStat(value: profile.following, label: "Following", systemImage: "person.crop.circle.badge.checkmark")
                Spacer(minLength: 0)
            }
        } else if case .failed = account.profile {
            Label("Couldn’t load profile details.", systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.secondary)
        } else {
            Skeleton(lines: 2)
        }
        Divider()
        activity
    }

    private func details(_ profile: GitHubProfile) -> some View {
        let items: [(String, String)] = [
            profile.company.map { ("building.2", $0) },
            profile.location.map { ("mappin.and.ellipse", $0) },
            profile.email.map { ("envelope", $0) },
            profile.createdAt.map { ("calendar", "Joined \($0.formatted(.dateTime.month(.wide).year()))") },
        ].compactMap { $0 }
        return HStack(spacing: 14) {
            ForEach(items, id: \.1) { item in
                Label(item.1, systemImage: item.0).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var activity: some View {
        HStack {
            Text("Activity").font(.subheadline.weight(.semibold))
            Spacer()
            if let calendar = account.contributions.value {
                Text("\(calendar.total.formatted()) contributions in the last year")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Reload", systemImage: "arrow.clockwise") { Task { await account.loadDetails(force: true) } }
                .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Reload GitHub activity")
        }
        switch account.contributions {
        case .loaded(let calendar):
            ContributionGraph(calendar: calendar)
        case .failed:
            Label("Couldn’t load your activity.", systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.secondary)
        default:
            Skeleton(lines: 4)
        }
    }

    // MARK: - Pieces

    private func avatar(_ user: GitHubUser) -> some View {
        AsyncImage(url: user.avatarURL.map(Self.sized)) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                Text(user.initials).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(colors: [.accentColor, .accentColor.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.1)))
        .accessibilityHidden(true)
    }

    private static func sized(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "s", value: "136")]
        return parts.url ?? url
    }

    private func message(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage).font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func signIn() {
        account.presentSignIn()
        // The sheet lives on the editor window; bring it forward.
        NSApp.windows.first { $0.canBecomeMain && $0.isVisible && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
    }
}

private struct AccountStat: View {
    let value: Int
    let label: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: systemImage).font(.caption).foregroundStyle(.secondary)
            Text(RelativeTime.compactCount(value)).font(.title3.weight(.semibold).monospacedDigit())
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Contribution graph

/// GitHub's five levels, drawn with Ulna's blues instead of green: empty is a faint neutral; the first two steps
/// are the light accent blue, then the primary (system accent) blue, then a deeper primary for the busiest days.
enum ContributionPalette {
    static let accentBlue = Color(red: 0.36, green: 0.68, blue: 1.0)

    static func color(level: Int) -> Color {
        switch level {
        case 1: accentBlue.opacity(0.45)
        case 2: accentBlue
        case 3: Color.accentColor
        case 4: Color.accentColor.mix(with: .black, by: 0.3)
        default: Color.primary.opacity(0.08)
        }
    }
}

struct ContributionGraph: View {
    let calendar: ContributionCalendar
    @State private var hovered: ContributionDay?
    @State private var availableWidth: CGFloat = 480

    private let gap: CGFloat = 2.5
    private let monthRow: CGFloat = 14
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private var columns: Int { max(calendar.weeks.count, 1) }
    private var cell: CGFloat { max(min((availableWidth - gap * CGFloat(columns - 1)) / CGFloat(columns), 14), 4) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            graph
            HStack {
                Text(hoverText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                legend
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Contribution graph")
        .accessibilityValue("\(calendar.total) contributions in the last year")
    }

    private var graph: some View {
        let cell = cell
        return Canvas { context, _ in
            drawMonths(&context, cell: cell)
            for (column, week) in calendar.weeks.enumerated() {
                for day in week {
                    let row = rowIndex(of: day.date)
                    let rect = CGRect(
                        x: CGFloat(column) * (cell + gap), y: monthRow + CGFloat(row) * (cell + gap), width: cell, height: cell
                    )
                    context.fill(Path(roundedRect: rect, cornerRadius: cell * 0.24), with: .color(ContributionPalette.color(level: day.level)))
                    if hovered == day {
                        let outline = Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: cell * 0.3)
                        context.stroke(outline, with: .color(.primary.opacity(0.6)), lineWidth: 1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: monthRow + 7 * cell + 6 * gap)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = day(at: point, cell: cell)
            case .ended: hovered = nil
            }
        }
    }

    private var hoverText: String {
        guard let day = hovered else { return " " }
        let count = day.count == 0 ? "No contributions" : "\(day.count) contribution\(day.count == 1 ? "" : "s")"
        return "\(count) on \(day.date.formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("Less").font(.caption2).foregroundStyle(.secondary)
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2).fill(ContributionPalette.color(level: level)).frame(width: 10, height: 10)
            }
            Text("More").font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Geometry

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// 0 = Sunday … 6 = Saturday.
    private func rowIndex(of date: Date) -> Int { Self.utc.component(.weekday, from: date) - 1 }

    private func day(at point: CGPoint, cell: CGFloat) -> ContributionDay? {
        let column = Int(point.x / (cell + gap))
        let row = Int((point.y - monthRow) / (cell + gap))
        guard calendar.weeks.indices.contains(column), (0..<7).contains(row) else { return nil }
        return calendar.weeks[column].first { rowIndex(of: $0.date) == row }
    }

    private func drawMonths(_ context: inout GraphicsContext, cell: CGFloat) {
        var lastMonth = -1
        var lastX: CGFloat = -100
        for (column, week) in calendar.weeks.enumerated() {
            guard let first = week.first else { continue }
            let month = Self.utc.component(.month, from: first.date)
            guard month != lastMonth else { continue }
            lastMonth = month
            let x = CGFloat(column) * (cell + gap)
            guard x - lastX > 28 else { continue }   // skip a label that would collide with the previous one
            lastX = x
            let name = Self.months[month - 1]
            context.draw(Text(name).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: x, y: 5), anchor: .leading)
        }
    }
}
