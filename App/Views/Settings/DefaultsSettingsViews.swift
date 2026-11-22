import CrewbaseCore
import SwiftUI

/// Settings › Agent Defaults: the time zone agents and routines use, and how many threads run at once.
struct AgentDefaultsSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var timeZone = ""
    @State private var maxRuns = 0

    /// Common zones; the Mac's own zone and the saved one are always offered too.
    private static let commonZones = ["America/Los_Angeles", "America/Denver", "America/Chicago", "America/New_York",
                                      "America/Sao_Paulo", "Europe/London", "Europe/Berlin", "Asia/Dubai",
                                      "Asia/Kolkata", "Asia/Singapore", "Asia/Manila", "Asia/Tokyo", "Australia/Sydney",
                                      "UTC"]

    var body: some View {
        SettingsPage(title: String(localized: "Agent Defaults"),
                     subtitle: String(localized: "Apply to every agent unless its own settings say otherwise.")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Time Zone"),
                              subtitle: String(localized: "Agents are told the time in this zone, and routines and scheduled workflows run on it.")) {
                    CBSelect(label: String(localized: "Time Zone"), selection: Binding(get: { timeZone }, set: setTimeZone),
                             options: zoneOptions, width: 250)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Threads at the Same Time"),
                              subtitle: String(localized: "Further messages wait in line until a running thread finishes.")) {
                    CBSelect(label: String(localized: "Threads at the Same Time"),
                             selection: Binding(get: { maxRuns }, set: setMaxRuns),
                             options: [0, 1, 2, 3, 4, 6, 8].map { ($0, $0 == 0 ? String(localized: "No Limit") : "\($0)") },
                             width: 140)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "While Working"),
                              subtitle: String(localized: "A message sent while an agent works waits for the reply (Queue), or stops it and continues with the new message (Steer).")) {
                    CBSegmented(selection: Binding(get: { model.whileWorkingDefault }, set: { model.setWhileWorkingDefault($0) }),
                                options: [(WhileWorking.queue, String(localized: "Queue")),
                                          (WhileWorking.steer, String(localized: "Steer"))])
                        .fixedSize()
                }
            }
        }
        .onAppear {
            timeZone = (try? model.database?.setting(SettingKey.timezone, as: String.self)).flatMap { $0 } ?? ""
            maxRuns = (try? model.database?.setting(SettingKey.maxConcurrentRuns, as: Int.self)).flatMap { $0 } ?? 0
        }
    }

    private var zoneOptions: [(value: String, title: String)] {
        var ids = Self.commonZones
        if !timeZone.isEmpty, !ids.contains(timeZone) { ids.insert(timeZone, at: 0) }
        let mac = TimeZone.current.identifier
        return [("", String(localized: "This Mac (\(mac))"))] + ids.filter { $0 != mac }.map { ($0, $0.replacingOccurrences(of: "_", with: " ")) }
    }

    private func setTimeZone(_ value: String) {
        timeZone = value
        // An empty value follows the Mac's time zone.
        try? model.database?.setSetting(SettingKey.timezone, value.isEmpty ? nil : value)
    }

    private func setMaxRuns(_ value: Int) {
        maxRuns = value
        try? model.database?.setSetting(SettingKey.maxConcurrentRuns, value)
        if let queue = model.queue { Task { await queue.setMaxConcurrent(value) } }
    }
}

/// Settings › Memory: how many memories each agent keeps.
struct MemorySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var limit = MemoryLimit.defaultValue

    var body: some View {
        SettingsPage(title: String(localized: "Memory"),
                     subtitle: String(localized: "Agents save short facts with the remember tool, and you can add your own in an agent's settings. Every memory goes into the agent's instructions on each run.")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Memories per Agent"),
                              subtitle: String(localized: "When an agent is full, it asks you which memory to forget. Each space's shared memories have the same limit.")) {
                    CBSelect(label: String(localized: "Memories per Agent"),
                             selection: Binding(get: { limit }, set: setLimit),
                             options: [32, 64, 128, 256, 384, 512].map { ($0, "\($0)") }, width: 120)
                }
            }
        }
        .onAppear { limit = model.database?.memoryLimit() ?? MemoryLimit.defaultValue }
    }

    private func setLimit(_ value: Int) {
        limit = value
        try? model.database?.setSetting(MemoryLimit.settingKey, value)
    }
}
