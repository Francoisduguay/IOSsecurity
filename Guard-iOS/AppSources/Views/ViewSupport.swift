import SwiftUI
import QRRoundsCore

/// A short explanation under a control.
struct HelpText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A problem to show in red, with its reason.
struct ProblemText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The result of the last scan, in its color.
struct OutcomeCard: View {
    let outcome: GuardController.Outcome

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(color)
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private var title: String {
        switch outcome {
        case .accepted:
            return "Accepted"
        case .refused:
            return "Refused"
        case .notSent:
            return "Not sent"
        case .noAnswer:
            return "No answer"
        }
    }

    private var message: String {
        switch outcome {
        case let .accepted(text), let .refused(text), let .notSent(text), let .noAnswer(text):
            return text
        }
    }

    private var symbol: String {
        switch outcome {
        case .accepted:
            return "checkmark.seal.fill"
        case .refused:
            return "xmark.octagon.fill"
        case .notSent, .noAnswer:
            return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch outcome {
        case .accepted:
            return .green
        case .refused:
            return .red
        case .notSent, .noAnswer:
            return .orange
        }
    }
}

/// "123 456": easier to compare with the station's screen.
func spacedCode(_ code: String) -> String {
    guard code.count == 6 else {
        return code
    }
    return String(code.prefix(3)) + " " + String(code.suffix(3))
}
