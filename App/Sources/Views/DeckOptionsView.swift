// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Native editor for the most-used deck options. Changes apply to the deck's
// preset, which may be shared with other decks (shown in the footer).

import AnkiKit
import SwiftUI

struct DeckOptionsView: View {
    let deckID: Int64
    let deckName: String

    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var options: SimpleDeckOptions?
    @State private var learnSteps = ""
    @State private var relearnSteps = ""
    @State private var error: String?

    var body: some View {
        Form {
            if let binding = Binding($options) {
                let o = binding.wrappedValue
                Section {
                    TextField("Preset name", text: binding.presetName)
                } header: {
                    Text("Preset")
                } footer: {
                    Text(o.presetUsedBy > 1 ? "Used by \(o.presetUsedBy) decks; changes affect all of them." : "")
                }
                Section("Daily Limits") {
                    Stepper("New cards/day: \(o.newPerDay)", value: binding.newPerDay, in: 0...9999, step: 5)
                    Stepper("Maximum reviews/day: \(o.reviewsPerDay)", value: binding.reviewsPerDay, in: 0...9999, step: 10)
                }
                Section {
                    LabeledContent("Learning steps") {
                        TextField("1m 10m", text: $learnSteps).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Relearning steps") {
                        TextField("10m", text: $relearnSteps).multilineTextAlignment(.trailing)
                    }
                    Stepper("Maximum interval: \(o.maximumInterval)d", value: binding.maximumInterval, in: 1...36500, step: 30)
                } header: {
                    Text("Steps")
                } footer: {
                    Text("Space-separated, e.g. \"1m 10m 1d\".")
                }
                Section("FSRS") {
                    Toggle("Use FSRS (all presets)", isOn: binding.fsrsEnabled)
                    if o.fsrsEnabled {
                        VStack(alignment: .leading) {
                            Text("Desired retention: \(o.desiredRetention, specifier: "%.2f")")
                            Slider(value: binding.desiredRetention, in: 0.70...0.99, step: 0.01)
                        }
                    }
                }
                Section("Burying") {
                    Toggle("Bury new siblings", isOn: binding.buryNew)
                    Toggle("Bury review siblings", isOn: binding.buryReviews)
                }
            } else if error == nil {
                ProgressView()
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(deckName)
        #if os(macOS)
        .formStyle(.grouped)
        .modifier(DesktopSheetChrome(title: deckName) {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { Task { await save() } }
                .keyboardShortcut(.defaultAction)
                .disabled(options == nil)
        })
        #else
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(options == nil)
            }
        }
        #endif
        .task { await load() }
    }

    private func load() async {
        guard let collection = app.collection else { return }
        let deckID = deckID
        do {
            let o = try await collection.run { try $0.simpleDeckOptions(deckID: deckID) }
            options = o
            learnSteps = StepsFormatter.format(o.learnSteps)
            relearnSteps = StepsFormatter.format(o.relearnSteps)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard let collection = app.collection, var o = options else { return }
        guard let learn = StepsFormatter.parse(learnSteps), let relearn = StepsFormatter.parse(relearnSteps) else {
            error = "Steps must be numbers with an optional s/m/h/d suffix."
            return
        }
        o.learnSteps = learn
        o.relearnSteps = relearn
        let deckID = deckID
        let toSave = o
        do {
            try await collection.run { try $0.saveSimpleDeckOptions(toSave, deckID: deckID) }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
