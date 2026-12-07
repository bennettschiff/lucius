import SwiftUI
import LuciusCore

struct DiagnosticReferenceView: View {
    let reference: DiagnosticReference

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(reference.title).fontWeight(.semibold)
                if let reading = reference.reading {
                    Spacer(minLength: 8)
                    Text(reading).monospacedDigit().fontWeight(.medium)
                }
            }
            if let scale = reference.scale {
                switch scale {
                case let .stages(stages, current):
                    HStack(spacing: 4) {
                        ForEach(Array(stages.enumerated()), id: \.offset) { index, stage in
                            stageLabel(stage, selected: current == index)
                        }
                    }
                case let .number(current, maximum, cutoff, reviewBelow, labels):
                    meter(current: current, maximum: maximum, cutoff: cutoff, reviewBelow: reviewBelow, labels: labels)
                }
            }
            Text(reference.detail).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(9)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func stageLabel(_ stage: DiagnosticReference.Stage, selected: Bool) -> some View {
        let color: Color = switch stage.tone {
        case .expected: .green
        case .monitor: .yellow
        case .review: .orange
        case .critical: .red
        }
        return VStack(spacing: 4) {
            Capsule().fill(color.opacity(selected ? 0.9 : 0.35)).frame(height: selected ? 5 : 3)
                .frame(height: 5)
            Text(stage.label)
                .fontWeight(selected ? .bold : .regular)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(selected ? "\(stage.label), measured state" : stage.label)
    }

    private func meter(current: Double?, maximum: Double, cutoff: Double?, reviewBelow: Bool?, labels: [String]) -> some View {
        VStack(spacing: 3) {
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - 10)
                let boundary = cutoff.map { min(1, max(0, $0 / maximum)) }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.15)).frame(height: 5)
                    if let boundary, let reviewBelow {
                        Capsule().fill(Color.orange.opacity(0.45))
                            .frame(width: reviewBelow ? boundary * width + 5 : (1 - boundary) * width + 5, height: 5)
                            .offset(x: reviewBelow ? 0 : boundary * width + 5)
                    }
                    if let boundary {
                        Rectangle().fill(.secondary).frame(width: 1, height: 13)
                            .offset(x: boundary * width + 5)
                    }
                    if let current, current.isFinite {
                        Circle().fill(Color.primary)
                            .overlay { Circle().strokeBorder(Theme.surface, lineWidth: 1.5) }
                            .frame(width: 10, height: 10)
                            .offset(x: min(1, max(0, current / maximum)) * width)
                    }
                }
                .frame(height: 14)
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            HStack {
                Text(labels.first ?? "")
                Spacer()
                Text(labels.last ?? "")
            }
            .monospacedDigit().foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }
}
