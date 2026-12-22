import SwiftUI
import RingBarCore

struct CurrencyPicker: View {
    @Binding var code: String
    let main: String
    let title: String
    @State private var open = false
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        Button {
            query = ""
            open = true
        } label: {
            HStack(spacing: 4) {
                Text(code).monospaced()
                Image(systemName: "chevron.down").font(.caption2)
            }
        }.accessibilityLabel(title + ", " + code)
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 8) {
                let matches = ExchangeRates.matching(query, main: main)
                TextField("Search currency name or code", text: $query)
                    .focused($searching).onAppear { searching = true }
                    .onSubmit { if let first = matches.first { code = first; open = false } }
                if matches.isEmpty { Text("No matching RBA currency").foregroundStyle(.secondary) }
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(matches, id: \.self) { item in
                            Button { code = item; open = false } label: {
                                HStack {
                                    Text(item).monospaced().bold()
                                    Text(ExchangeRates.name(item))
                                    Spacer()
                                    if item == main { Text("Main").font(.caption).foregroundStyle(.secondary) }
                                    if item == code { Image(systemName: "checkmark") }
                                }.padding(5).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.id(query)
            }.padding(12).frame(width: 316, height: 300)
        }
    }
}

/// Keep the currency fallback distinct from partial pricing (†), including inside chart labels.
func marked(_ value: String) -> Text {
    guard value.contains("*") else { return Text(verbatim: value) }
    var text = AttributedString(value)
    for run in text.characters.indices where text.characters[run] == "*" {
        text[run..<text.characters.index(after: run)].foregroundColor = .red
    }
    return Text(text)
}
