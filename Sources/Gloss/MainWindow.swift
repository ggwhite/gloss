import GlossCore
import SwiftUI

/// The pages of the one main window.
enum Page: String, CaseIterable, Identifiable {
    case overview, quiz, words, addWord, stats, fix, settings

    var id: String { rawValue }
    var title: String { look.title }
    var symbol: String { look.symbol }

    private var look: (title: String, symbol: String) {
        switch self {
        case .overview: ("Overview", "square.grid.2x2.fill")
        case .quiz: ("Quiz", "character.book.closed.fill")
        case .words: ("Words", "text.book.closed.fill")
        case .addWord: ("Add Word", "plus.square.fill")
        case .stats: ("Stats", "chart.bar.fill")
        case .fix: ("Fix My English", "wand.and.stars")
        case .settings: ("Settings", "gearshape.fill")
        }
    }
}

/// Which page the main window shows. The menu, shortcuts and notifications set it.
final class Navigator: ObservableObject {
    @Published var page: Page = .overview
}

/// A page's large title with a line under it.
struct PageTitle: View {
    let title: String
    let subtitle: String

    init(_ title: String, _ subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 26, weight: .bold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    /// Puts a page's content in a scroll view, at most `width` wide, centred.
    func page(width: CGFloat = .infinity, top: CGFloat = 40) -> some View {
        ScrollView {
            padding(.horizontal, 28)
                .padding(.top, top)
                .padding(.bottom, 24)
                .frame(maxWidth: width)
                .frame(maxWidth: .infinity)
        }
    }
}

/// Gloss's one window: a glass sidebar and the selected page.
struct MainWindowView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var router: Router
    @EnvironmentObject var nav: Navigator
    @Namespace private var selection
    @State private var hovered: Page?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 210)
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
            detail
                .id(nav.page)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(Motion.spring.scaled, value: nav.page)
        .frame(minWidth: 900, minHeight: 640)
        .fontDesign(.rounded)
        .background {
            // ⌘W closes the window (a menu bar app has no File menu to provide it).
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.frame(height: 30) // room for the window buttons
            HStack(spacing: 10) {
                FloatingAppIcon(size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Gloss").font(.system(size: 17, weight: .bold))
                    Text("English from your notes").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 14)

            ForEach(Page.allCases) { sidebarRow($0) }
            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                shortcutHint(router.openHotKeyLabel(), "open Gloss")
                shortcutHint(router.hotKeyLabel(), "fix selected text")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            Button { router.quit() } label: { Label("Quit Gloss", systemImage: "power") }
                .buttonStyle(.smallPill)
                .padding(.horizontal, 6)
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.18))
    }

    private func sidebarRow(_ page: Page) -> some View {
        let selected = nav.page == page
        return Button { withAnimation(Motion.spring.scaled) { nav.page = page } } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Theme.link)
                    .frame(width: 20)
                Text(page.title).font(.system(size: 14, weight: selected ? .bold : .medium))
                Spacer(minLength: 0)
                if page == .quiz, model.dueCount > 0 {
                    Text("\(model.dueCount)")
                        .font(.caption.weight(.bold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.bad))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Capsule())
            .background {
                if selected {
                    Capsule()
                        .fill(.across(Theme.accent.opacity(0.75), Theme.violet.opacity(0.55)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                        .shadow(color: Theme.accent.opacity(0.5), radius: 10, y: 3)
                        .matchedGeometryEffect(id: "selected", in: selection)
                } else if hovered == page {
                    Capsule().fill(Color.white.opacity(0.07))
                }
            }
            .offset(x: hovered == page && !selected ? 3 : 0)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy.scaled) { hovered = h ? page : (hovered == page ? nil : hovered) } }
        .keyboardShortcut(KeyEquivalent(Character(String(Page.allCases.firstIndex(of: page)! + 1))), modifiers: .command)
    }

    private func shortcutHint(_ keys: String, _ what: String) -> some View {
        HStack(spacing: 6) {
            Text(keys).font(.caption.weight(.semibold)).foregroundStyle(Theme.link)
            Text(what).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Pages

    @ViewBuilder private var detail: some View {
        switch nav.page {
        case .overview: HomeView(startQuiz: { nav.page = .quiz }, width: nil, inWindow: true).page(top: 30)
        case .quiz: quizPage
        case .stats: StatsView()
        case .words: WordsView()
        case .addWord: AddWordView()
        case .fix: FixPage()
        case .settings:
            VStack(alignment: .leading, spacing: 0) {
                PageTitle("Settings", "Gloss only reads your vault; it never writes to it.")
                    .padding(.horizontal, 28)
                SettingsView(settings: model.settings)
            }
            .padding(.top, 40)
        }
    }

    private var quizPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageTitle("Quiz", "\(model.dueCount) card\(model.dueCount == 1 ? "" : "s") due · from your 拼字 notes")
            QuizView(width: 600, showsFooter: false)
            HStack(spacing: 14) {
                keyTip("↩", "check / next")
                keyTip("⌘P", "hear the word")
                keyTip("⌘1–7", "switch pages")
            }
            .padding(.leading, 4)
        }
        .page()
    }

    private func keyTip(_ key: String, _ what: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.caption.weight(.bold))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .glassCard(radius: 6, strength: 0.08)
            Text(what).font(.caption).foregroundStyle(.secondary)
        }
    }
}
