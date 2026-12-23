import SwiftUI
import RingBarCore

extension DashboardView {
    var hasPeers: Bool { model.machines.contains { !$0.local } }

    var machineMenu: some View {
        filterMenu(machineTitle, symbol: "desktopcomputer") {
            Picker("Machine", selection: $model.machineFilter) {
                Text("All machines").tag(String?.none)
                Text("This Mac").tag(Optional(HistoryMachine.thisMac))
                ForEach(model.machines.filter { !$0.local }) { machine in
                    Text(machine.name).tag(Optional(machine.id))
                }
            }.pickerStyle(.inline)
        }.frame(maxWidth: 182)
            .onChange(of: model.machineFilter) { _, _ in Task { await model.load() } }
    }

    private var machineTitle: String {
        guard let id = model.machineFilter else { return "All machines" }
        if id == HistoryMachine.thisMac { return "This Mac" }
        return model.machines.first { $0.id == id }?.name ?? "Machine"
    }

    var machinesPanel: some View {
        let total = model.machines.reduce(Int64(0)) { $0 + $1.tokens }
        return panel {
            HStack(spacing: 6) {
                Label("Machines", systemImage: "desktopcomputer").font(.headline)
                Spacer()
                if let status = model.sharing {
                    let tint = status.kind == .working ? burnText : palette.amber
                    Image(systemName: status.kind == .working ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 10)).foregroundStyle(tint).accessibilityHidden(true)
                    Text(status.text).font(.caption).foregroundStyle(status.kind == .working ? palette.muted : tint)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(model.machines) { machine in
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(machine.name + (machine.local ? " · This Mac" : "")).fontWeight(.medium)
                        note(machine.lastSeen.map { "Last contact " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "Local history")
                    }
                    Spacer()
                    Text(count(machine.tokens) + " tokens").monospacedDigit()
                    Text(total > 0 ? DisplayFormatter.percent(Double(machine.tokens) / Double(total)) : "—")
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                }
            }
        }
    }
}
