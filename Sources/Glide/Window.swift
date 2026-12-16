import GlideCore
import GlideHUD
import GlideVoice
import SwiftUI

/// What the window shows about this Mac and the models, read again every two seconds while it is open.
struct Status {
    var models: [String] = []
    var claude = false, hasKey = false, accessibility = false, microphone = false
    var memory = ""
    var today: [String] = []
}

/// Glide's one window: a box to type a request in, and every setting the menu-bar menu has, as switches and pickers.
struct MainView: View {
    @ObservedObject var app: App  // the text being typed lives there too: without Xcode, SwiftUI's @State cannot be built

    /// The overlay's colours: cyan on this Mac, violet when Claude is working, amber when Glide waits for the person.
    var tint: Color {
        switch app.shown {
        case .thinkingClaude: Color(red: 0.64, green: 0.50, blue: 1.00)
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
            .padding(.horizontal, 22).padding(.top, 40).padding(.bottom, 4)

            HStack(alignment: .top, spacing: 0) {
                Form {
                    Section("Voice") {
                        Toggle("Listen for the name", isOn: Binding(get: { app.config.wake }, set: { app.setWake($0) }))
                        TextField("Name", text: app.bind(\.wakeName), prompt: Text("Jarvis"))
                        if app.config.wake, !app.overheard.isEmpty { LabeledContent("Last heard", value: app.overheard).lineLimit(1) }
                        Picker("Talk key", selection: Binding(get: { app.config.talkKey }, set: { app.setTalkKey($0) })) {
                            ForEach(HoldKey.keys.map(\.name), id: \.self) { Text(HoldKey.label($0)).tag($0) }
                        }
                        Toggle("Speak replies", isOn: app.bind(\.speak))
                    }
                    Section("Brain") {
                        Picker("Plans with", selection: app.bind(\.brain)) {
                            Text("This Mac first, Claude when needed").tag("auto")
                            Text("This Mac only").tag("local")
                            Text("Claude only").tag("claude")
                        }
                        if app.status.models.isEmpty {
                            LabeledContent("Local model") { Text("LM Studio is not running").foregroundStyle(.red) }
                        } else {
                            Picker("Local model", selection: app.bind(\.plannerModel)) {
                                ForEach(Array(Set(app.status.models + [app.config.plannerModel])).sorted(), id: \.self) { Text($0).tag($0) }
                            }
                        }
                        LabeledContent("Claude Code") {
                            if app.status.claude { Text("Connected").foregroundStyle(.green) } else { Button("Open in Terminal") { app.startClaude() } }
                        }
                        LabeledContent("Claude API key") { Button(app.status.hasKey ? "Change" : "Add a key") { app.setKey() } }
                        if app.status.hasKey {
                            Picker("Model on your key", selection: app.bind(\.claudeModel)) {
                                Text("Claude Opus 5.5").tag("claude-opus-5-5")
                                Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
                            }
                        }
                    }
                    HStack {
                        Button(app.recorder.isRecording ? "Stop teaching" : "Teach a task") { app.teach() }
                        Button("Recipes") { app.showFile("recipes.json") }
                        Button("Settings file") { app.showFile("config.json") }
                        Button("Activity log") { app.showFile("log") }
                    }
                }
                Form {
                    Section("Safety") {
                        ForEach(App.switches.indices, id: \.self) { i in
                            Toggle(App.switches[i].title, isOn: Binding(get: { app.config[keyPath: App.switches[i].key] }, set: { _ in app.flipSafety(i) }))
                        }
                    }
                    Section("This Mac") {
                        LabeledContent("Accessibility") {
                            if app.status.accessibility { Text("On").foregroundStyle(.green) } else { Button("Turn on") { app.allowAccessibility() } }
                        }
                        LabeledContent("Microphone") {
                            if app.status.microphone { Text("On").foregroundStyle(.green) } else { Button("Turn on") { app.allowMicrophone() } }
                        }
                        LabeledContent("Memory free", value: app.status.memory)
                        ForEach(app.status.today, id: \.self) { line in
                            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                            LabeledContent(parts[0], value: parts.count > 1 ? parts[1] : "")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
        }
        .tint(tint)
        .toggleStyle(.switch)
    }
}
