import SwiftUI
import VitalsClaude
import VitalsCore

extension ClaudeSessionsSnapshot.Turn {
    @MainActor var boardColor: Color {
        switch self {
        case .working: Color(nsColor: Palette.blue)
        case .needsYou, .asksYou: Color(nsColor: Palette.amber)
        case .done: Color(nsColor: Palette.mint)
        case .terminalClosed: Color(nsColor: Palette.coral)
        case .open, .unknown: Color(nsColor: Palette.secondary)
        }
    }
}

/// An agent as a card: its state as a bar and a word, its name, what the chat is about, and what it runs on. The
/// Agents window and the recipients in Message agents draw the same one, so an agent looks the same in both. Each
/// puts its own controls into it. The menu draws its cards in AppKit (`AgentCardView`) from the same model.
struct AgentCardFace<Leading: View, BeforeState: View, AfterState: View, BesideTitle: View, Details: View>: View {
    let row: AgentSessionRow
    let model: ClaudeSectionModel
    /// Under the pointer, or ticked.
    var raised = false
    var open = false
    @ViewBuilder var leading: Leading
    @ViewBuilder var beforeState: BeforeState
    @ViewBuilder var afterState: AfterState
    @ViewBuilder var besideTitle: BesideTitle
    @ViewBuilder var details: Details

    private var isListed: Bool { model.place(row) != .unlisted }

    var body: some View {
        let status = model.status(row)
        let accent = status.turn.boardColor
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(status.turn == .open || status.turn == .unknown ? accent.opacity(0.45) : accent)
                .frame(width: 3)
                .padding(.vertical, 8)
                .padding(.leading, 4)

            leading

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(model.boardName(row))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        // Before the empty space beside it, which would otherwise take half.
                        .layoutPriority(1)
                    Spacer(minLength: 6)
                    beforeState
                    Text(status.boardText)
                        .font(.system(size: 10, weight: .bold))
                        .fixedSize()
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.16)))
                    afterState
                }
                HStack(spacing: 6) {
                    if let subtitle = model.cardSubtitle(row) {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                    besideTitle
                }
                telemetryRow
                if let alert = model.cardAlert(row) {
                    Text(alert.text)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: alert.tone.color))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: alert.tone.color).opacity(0.14)))
                }
                details
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.white.opacity(raised ? 0.09 : open ? 0.07 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(isListed ? (raised || open ? 0.17 : 0.09) : 0.3),
                              style: StrokeStyle(lineWidth: 1, dash: isListed ? [] : [5, 4]))
        )
    }

    private var telemetryRow: some View {
        let ctx = model.compactContext(row)
        let chip = model.compactCacheChip(row)
        return HStack(spacing: 6) {
            Text(row.harnessBadge)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.09)))

            if row.isDetachedSurface {
                let isCold = model.isDetachedCold(row)
                Text("detached")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isCold ? Color(nsColor: Palette.amber) : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isCold ? Color(nsColor: Palette.amber).opacity(0.18) : .white.opacity(0.08))
                    )
            }

            if let ws = row.shortWorkspace {
                Text(ws)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if !ctx.text.isEmpty {
                Text(ctx.text)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(ctx.tone == .neutral ? .secondary : Color(nsColor: ctx.tone.color))
            }

            if let chip {
                cacheChipView(chip)
            }
        }
    }

    @ViewBuilder
    private func cacheChipView(_ chip: CompactCacheChip) -> some View {
        let color = Color(nsColor: chip.tone.color)
        switch chip.kind {
        case .gauge(let fraction):
            HStack(spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(color.opacity(0.24))
                        Capsule().fill(color).frame(width: max(4, geo.size.width * min(max(fraction, 0), 1)))
                    }
                }
                .frame(width: 28, height: 5)
                Text(chip.text)
                    .lineLimit(1)
                    .fixedSize()
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(color)
            }
        case .dot(let symbol):
            Text("\(symbol) \(chip.text)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(color)
        case .pill:
            Text(chip.text)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(color)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(color.opacity(0.16)))
        }
    }
}

struct AgentCardChevron: View {
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
