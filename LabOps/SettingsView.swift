import SwiftUI

struct SettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var address: String
    @State private var newKey = ""
    @State private var removeKey = false
    @State private var error: String?
    @State private var confirmingClear = false
    @State private var confirmingKeyReset = false
    @State private var keyResetResult: Bool?
    @State private var ownCode: String?

    init(app: AppModel) {
        self.app = app
        _address = State(initialValue: app.config?.baseURL.absoluteString ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://name.ts.net/", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Dashboard address")
                } footer: {
                    Text("The lab server's Tailscale HTTPS address. Tailscale must be connected on this iPhone.")
                }

                Section {
                    SecureField(app.hasKey ? "Key saved. Type to replace it" : "Optional", text: $newKey)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if app.hasKey {
                        Toggle("Remove saved key", isOn: $removeKey)
                    }
                } header: {
                    Text("Access key")
                } footer: {
                    Text("Kept in this iPhone's Keychain only and sent to the server as k=. Leave empty if the server doesn't use one.")
                }

                Section {
                    Toggle("Page handles safe areas", isOn: $app.pageHandlesSafeAreas)
                } header: {
                    Text("Display")
                } footer: {
                    Text("On: the dashboard fills the whole screen and keeps its own content clear of the camera and system bars. Turn on only when the page supports it. Off: Lab Ops keeps the dashboard inside the safe area.")
                }

                Section {
                    LabeledContent("This iPhone's code") {
                        Text(ownCode ?? "…").monospaced()
                    }
                    Button("Reset terminal key", role: .destructive) { confirmingKeyReset = true }
                } header: {
                    Text("Terminal key")
                } footer: {
                    Text(TerminalKeyReset.footer(result: keyResetResult))
                }

                Section {
                    Button("Clear website data", role: .destructive) { confirmingClear = true }
                } footer: {
                    Text("Removes cookies and storage for the dashboard in this app. Safari is not affected.")
                }

                #if DEBUG
                Section("Debug") {
                    Button("Use local prototype") {
                        address = "http://localhost:8795/option-d-tree-ring.html"
                    }
                    Button("Show safe-area probe") {
                        app.showProbe()
                        dismiss()
                    }
                }
                #endif

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                }

                // Owner rule: nothing in the top-right corner (the Duo's island covers it),
                // so Save sits at the bottom of the form instead of in the toolbar.
                Section {
                    Button(action: save) {
                        Text("Save").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if app.config != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
            .confirmationDialog("Reset the terminal key?", isPresented: $confirmingKeyReset, titleVisibility: .visible) {
                Button("Reset", role: .destructive) {
                    Task {
                        keyResetResult = await TerminalKeyReset.run { await SecureEnclaveSigner.app.reset() }
                        await loadOwnCode()
                    }
                }
            } message: {
                Text("This iPhone will need to pair with the terminal again.")
            }
            .confirmationDialog("Clear website data?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) {
                    Task { await app.clearWebsiteData() }
                }
            } message: {
                Text("You'll need to pair or sign in again where the dashboard asks for it.")
            }
        }
        .interactiveDismissDisabled(app.config == nil)
        .task { await loadOwnCode() }
    }

    /// PBc: this iPhone's own matching code, from its Secure Enclave public key in canonical
    /// device-key form, or "No key yet". Reading it needs no Touch ID.
    private func loadOwnCode() async {
        ownCode = MatchingCode.ownCode(publicKey: await SecureEnclaveSigner.app.existingPublicKey())
    }

    private func save() {
        let change: AppModel.KeyChange =
            !newKey.isEmpty ? .set(newKey) : (removeKey ? .remove : .keep)
        if let message = app.applySettings(address: address, key: change) {
            error = message
        } else {
            newKey = ""
            dismiss()
        }
    }
}

/// The Settings "Reset terminal key" action and the words it leaves on screen.
enum TerminalKeyReset {
    /// Runs the reset and returns whether the key is really gone.
    static func run(_ reset: @Sendable () async -> Bool) async -> Bool {
        await reset()
    }

    /// The footer under the reset button: the usual help, or the outcome of the last reset.
    static func footer(result: Bool?) -> String {
        if result == true {
            return "Done. Open the Terminal tab and pair this iPhone again with a code from another device."
        }
        if result == false {
            return "Could not reset the terminal key; it is still in place. Try again. If it keeps failing, restart the app."
        }
        return "When another device approves this iPhone, its Lab Ops app shows this code. Reset forgets this iPhone's Touch ID key for the lab terminal. Use it if Touch ID stops unlocking the terminal; then pair again."
    }
}
