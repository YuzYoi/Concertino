import SwiftUI

/// A single vector catalogue shared by macOS and iOS. Each section has twelve
/// pages, in the same order as the motif slots stored in the group journal.
struct GroupVector: View {
    enum Section: Int, CaseIterable {
        case instruments, instrumentsColor, players, playersColor, detectivesColor, clues, cluesColor

        var isInk: Bool { self == .instruments || self == .players || self == .clues }

        var isRoom: Bool {
            switch self {
            case .instruments, .instrumentsColor, .clues, .cluesColor: true
            case .players, .playersColor, .detectivesColor: false
            }
        }
    }

    static let document: CGPDFDocument? = {
        #if os(iOS)
        let url = Bundle.main.url(forResource: "GroupArt", withExtension: "pdf")
        #else
        let url = AppResources.bundle.url(forResource: "GroupArt", withExtension: "pdf", subdirectory: "Marks")
        #endif
        guard let url, let book = CGPDFDocument(url as CFURL),
              book.numberOfPages == Section.allCases.count * ScoreTheme.count else { return nil }
        return book
    }()

    @Environment(\.colorScheme) private var scheme
    let section: Section
    let slot: Int
    let size: CGFloat

    var body: some View {
        let offset = section.rawValue * ScoreTheme.count + ScoreTheme.slot(slot)
        let invert = scheme == .dark && section.isInk
        if let page = Self.document?.page(at: offset + 1) {
            Canvas { context, bounds in
                if invert { context.addFilter(.colorInvert()) }
                context.withCGContext { cg in
                    cg.translateBy(x: 0, y: bounds.height)
                    cg.scaleBy(x: 1, y: -1)
                    cg.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(origin: .zero, size: bounds),
                                                            rotate: 0, preserveAspectRatio: true))
                    cg.drawPDFPage(page)
                }
            }
            .frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Image(systemName: section.isRoom ? "person.2" : "person")
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}
