import SwiftUI
import AntennaCore

/// Country filter pill: click opens a popover with a type-to-filter search box above the country list.
/// Enter picks the top match, arrow keys move the highlight, Esc closes.
struct CountryPickerPill: View {
    @ObservedObject var guide: GuideModel
    let teal: Color
    @State private var open = false
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var fieldFocused: Bool

    private var title: String {
        guide.filter.country.map { "Country: \(guide.countryName($0))" } ?? "Country"
    }

    var body: some View {
        Button { query = ""; highlighted = 0; open.toggle() } label: {
            Text((title.count > 24 ? String(title.prefix(23)) + "…" : title) + " ▾")
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(guide.filter.country != nil ? Color.black : Color.white)
                .background(Capsule().fill(guide.filter.country != nil ? teal : .white.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .popover(isPresented: $open, arrowEdge: .bottom) { panel }
    }

    private var matches: [(code: String, name: String, flag: String, count: Int)] {
        CountryMatcher.rank(guide.countryOptions, query: query)
    }

    private func pick(_ code: String?) {
        guide.filter.country = code
        guide.filter.subdivision = nil
        open = false
    }

    private var panel: some View {
        let rows = matches
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Type a country", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($fieldFocused)
                    .onSubmit { if rows.indices.contains(highlighted) { pick(rows[highlighted].code) } }
                    .onChange(of: query) { _, _ in highlighted = 0 }
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(rows.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if query.isEmpty {
                            row(label: "All Countries", selected: guide.filter.country == nil, highlighted: false) { pick(nil) }
                            Divider().padding(.vertical, 3)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.code) { i, c in
                            row(label: "\(c.flag) \(c.name) (\(c.count))", selected: guide.filter.country == c.code, highlighted: i == highlighted) { pick(c.code) }
                                .id(c.code)
                        }
                        if rows.isEmpty {
                            Text("No country matches “\(query)”").foregroundStyle(.secondary).padding(8)
                        }
                    }
                }
                .onChange(of: highlighted) { _, i in if rows.indices.contains(i) { proxy.scrollTo(rows[i].code) } }
            }
        }
        .padding(10)
        .frame(width: 280, height: 380)
        .onAppear { DispatchQueue.main.async { fieldFocused = true } }
    }

    private func row(label: String, selected: Bool, highlighted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(label).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(teal) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(highlighted ? teal.opacity(0.25) : .clear))
        }
        .buttonStyle(.plain)
    }
}
