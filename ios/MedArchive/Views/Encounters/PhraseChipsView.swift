import SwiftUI

struct PhraseChipsView: View {
    let phrases: [String]
    var isSelected: (String) -> Bool
    var onTap: (String) -> Void
    var identifierPrefix: String = "phrase_chip"

    var body: some View {
        ChipsFlowLayout(spacing: 8) {
            ForEach(phrases, id: \.self) { phrase in
                let selected = isSelected(phrase)
                Button {
                    onTap(phrase)
                } label: {
                    Text(phrase)
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? AppTheme.primary : AppTheme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(selected ? AppTheme.primarySoft : AppTheme.bg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(selected ? AppTheme.primary.opacity(0.5) : AppTheme.line.opacity(0.45), lineWidth: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(identifierPrefix)_\(phrase)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

struct ChipsFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var maxX: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += size.width + spacing
            rowH = max(rowH, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: min(maxWidth, maxX), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
