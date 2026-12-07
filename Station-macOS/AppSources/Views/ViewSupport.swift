import SwiftUI

/// The sentence to show for an error. Core's errors all have one (`CustomStringConvertible`).
func sentence(for error: Error) -> String {
    if let described = error as? CustomStringConvertible {
        return described.description
    }
    return error.localizedDescription
}

extension View {
    /// Shows `problem` in an alert while it isn't nil; OK clears it.
    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("Not done", isPresented: Binding(get: { problem.wrappedValue != nil },
                                               set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {
                problem.wrappedValue = nil
            }
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}

/// A line of grey help under a control.
struct HelpText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
