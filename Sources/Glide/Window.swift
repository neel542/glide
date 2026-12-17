import GlideCore
import GlideHUD
import GlideVoice
import SwiftUI

/// What the window shows about this Mac, the models and what Glide has done, read again every two seconds while it is open.
struct Status {
    var models: [String] = []
    var claude = false, hasKey = false, accessibility = false, microphone = false, sight = false
    /// The two AIs that can be connected, each named with what it still needs when it is not ready.
    var claudePlan = "Claude", chatgpt = "ChatGPT"
    var entries: [Entry] = []
    var spentToday = 0.0  // dollars on the person's Claude API key today
}

/// One request in the Activity list: what was asked, what Glide said, what did it, how long it took and the steps.
struct Entry: Identifiable {
    let id: Int
    let time, asked, said, by, status, took, steps: String
}

/// Glide's one window: a box to type a request in, the list of what Glide did, and its settings.
struct MainView: View {
    @ObservedObject var app: App  // the text being typed lives there too: without Xcode, SwiftUI's @State cannot be built

    static let violet = Color(red: 0.64, green: 0.50, blue: 1.00)
    /// The overlay's colours: cyan on this Mac, violet when Claude is working, amber when Glide waits for the person.
    var tint: Color {
        switch app.shown {
        case .thinkingClaude: MainView.violet
        case .waiting: Color(red: 1.00, green: 0.72, blue: 0.28)
        default: Color(red: 0.25, green: 0.86, blue: 1.00)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Circle().strokeBorder(tint, lineWidth: 3).frame(width: 36, height: 36).shadow(color: tint, radius: 8)
                    .overlay(Circle().fill(tint).frame(width: 8, height: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.headline).font(.system(size: 15, weight: .medium))
                    if !app.last.isEmpty { Text(app.last).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(3) }
                }
                TextField("", text: $app.typing, prompt: Text("Type what you want done, then press Return"))
                    .textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: .infinity)
                    .onSubmit { app.typed() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22).padding(.top, 40).padding(.bottom, 12)

            Picker("", selection: $app.pane) {
                Text("Activity").tag("activity")
                Text("Settings").tag("settings")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220).padding(.bottom, 12)

            if app.pane == "activity" { activity } else { settings }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .tint(tint)
        .toggleStyle(.switch)
    }

    // MARK: what Glide did

    var activity: some View {
        let entries = app.status.entries
        return VStack(alignment: .leading, spacing: 0) {
            if entries.isEmpty {
                Text("Your requests show up here, with what Glide did.")  // how to ask is the line at the top, said once
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(16)
            } else {
                HStack {
                    Text("\(entries.count) \(entries.count == 1 ? "request" : "requests")" + (app.status.spentToday > 0 ? String(format: ", Claude today $%.3f", app.status.spentToday) : ""))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { app.clearHistory() }.controlSize(.small)
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                Divider()
                // a short list is as tall as its rows; a long one scrolls
                if entries.count > 5 { ScrollView { rows(entries) } } else { rows(entries) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
        .padding(.horizontal, 22).padding(.bottom, 22)
    }

    func rows(_ entries: [Entry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { e in
                row(e)
                if e.id != entries.last?.id { Divider().opacity(0.5) }
            }
        }
    }

    /// How a request ended, as a colour and the word that goes with it. A finished one needs no word: its answer says so.
    static func ending(_ status: String) -> (colour: Color, word: String) {
        switch status {
        case "done", "ok": (.green, "")
        case "ask_user": (.orange, "Asked you")
        case "handed_off": (.orange, "Passed on")
        case "cancelled": (.orange, "Stopped")
        case "interrupted": (.orange, "You took over")
        case "declined": (.orange, "You said no")
        case "denied": (.red, "Blocked")
        default: (.red, "Did not finish")
        }
    }

    func row(_ e: Entry) -> some View {
        let end = MainView.ending(e.status)
        return HStack(alignment: .top, spacing: 12) {
            Circle().fill(end.colour).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.asked).font(.system(size: 14, weight: .medium)).lineLimit(2)
                if !e.said.isEmpty { Text(e.said).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(3) }
                if !e.steps.isEmpty { Text(e.steps).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(2) }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 3) {
                Text(e.by).font(.system(size: 12, weight: .medium)).foregroundStyle(e.by.hasPrefix("Claude") ? MainView.violet : Color(red: 0.25, green: 0.86, blue: 1.00))
                Text(e.took).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                if !end.word.isEmpty { Text(end.word).font(.system(size: 12, weight: .medium)).foregroundStyle(end.colour) }
                Text(e.time).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    // MARK: settings

    // Two columns of the same height: what Glide thinks with and how it hears on the left, what it may do and how it looks on the
    // right. Each column's rows are counted in App.settingsColumns, which sizes the window, so a row added here is added there too.
    var settings: some View {
        HStack(alignment: .top, spacing: 0) {
            Form {
                Section("Thinks with") {
                    Picker("Mode", selection: app.bind(\.brain)) {
                        Text("This Mac only").tag("local")
                        Text("This Mac, then the connected AI").tag("auto")
                        Text("Connected AI only").tag("connected")
                    }
                    Picker("Connected AI", selection: app.bind(\.connect)) {
                        Text("None").tag("")
                        Text(app.status.claudePlan).tag("claude")
                        Text(app.status.chatgpt).tag("chatgpt")
                    }
                    if app.config.brain != "connected" {  // with no local model asked, none is offered
                        if app.status.models.isEmpty {
                            LabeledContent("Local model") { Text("LM Studio is not running").foregroundStyle(app.config.connect.isEmpty ? .red : .secondary) }
                        } else {
                            Picker("Local model", selection: app.bind(\.plannerModel)) {
                                ForEach(Array(Set(app.status.models + [app.config.plannerModel, ""])).sorted(), id: \.self) { Text($0.isEmpty ? "The one that is loaded" : $0).tag($0) }
                            }
                        }
                    }
                    LabeledContent("Claude API key") { Button(app.status.hasKey ? "Change" : "Add") { app.setKey() } }
                    if app.status.hasKey {
                        Picker("Model on your key", selection: app.bind(\.claudeModel)) {
                            Text("Claude Opus 5.5").tag("claude-opus-5-5")
                            Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
                        }
                    }
                }
                Section("Voice") {
                    Picker("Shortcut", selection: Binding(get: { app.config.shortcut }, set: { app.setShortcut($0) })) {
                        ForEach(Hotkey.choices, id: \.self) { Text(Hotkey.label($0)).tag($0) }
                    }
                    Toggle("Listen for the name", isOn: Binding(get: { app.config.wake }, set: { app.setWake($0) }))
                    if app.config.wake {
                        TextField("Name", text: app.bind(\.wakeName), prompt: Text("Jarvis"))
                        if !app.overheard.isEmpty { LabeledContent("Last heard", value: app.overheard).lineLimit(1) }
                    }
                    Toggle("Speak replies", isOn: Binding(get: { app.config.speak }, set: { app.setSpeak($0) }))
                    Toggle("Best hearing (4 GB download)", isOn: Binding(get: { app.config.bestHearing }, set: { app.setBestHearing($0) }))
                    // kept as typed, commas and all, so a comma can be typed: each name is trimmed where it is used
                    TextField("Names it should know", text: Binding(get: { app.config.words.joined(separator: ",") }, set: {
                        app.config.words = $0.components(separatedBy: ",")
                        app.save()
                    }), prompt: Text("Asha, Turnstile"))
                    Toggle("Ignore talk that is not for \(app.config.wakeName)", isOn: app.bind(\.skipOthers))
                }
            }
            Form {
                // a permission is only listed while it is off
                if !(app.status.accessibility && app.status.microphone && app.status.sight) {
                    Section("Needs you") {
                        if !app.status.accessibility { LabeledContent("Accessibility, to click and type") { Button("Turn on") { app.allowAccessibility() } } }
                        if !app.status.microphone { LabeledContent("Microphone, to speak to it") { Button("Turn on") { app.allowMicrophone() } } }
                        if !app.status.sight { LabeledContent("Screen Recording, to see pictures") { Button("Turn on") { app.allowScreen() } } }
                    }
                }
                Section("Safety") {
                    ForEach(App.switches.indices, id: \.self) { i in
                        Toggle(App.switches[i].title, isOn: Binding(get: { app.config[keyPath: App.switches[i].key] }, set: { _ in app.flipSafety(i) }))
                    }
                    if !app.config.alwaysAllow.isEmpty {  // what was answered "Always allow" here, asked about again in one click
                        LabeledContent("Always allowed: \(app.config.alwaysAllow.count)") { Button("Ask again") { app.forgetAlways() } }
                    }
                }
                Section("Overlay") {
                    Picker("Size", selection: Binding(get: { app.config.overlaySize }, set: { app.setOverlaySize($0) })) {
                        ForEach(App.sizes, id: \.key) { Text($0.title).tag($0.key) }
                    }
                }
                Section("Teach") {
                    LabeledContent("Do a task once, Glide repeats it") { Button(app.recorder.isRecording ? "Stop" : "Start") { app.teach() } }
                    if app.pilot.recipes.all.count > 0 {
                        LabeledContent("Saved tasks: \(app.pilot.recipes.all.count)") { Button("Show") { app.showFile("recipes.json") } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
