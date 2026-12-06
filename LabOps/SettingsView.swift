import SwiftUI

struct SettingsView: View {
    @Bindable var model: DashboardModel
    @Environment(\.dismiss) private var dismiss

    @State private var address: String
    @State private var newKey = ""
    @State private var removeKey = false
    @State private var error: String?
    @State private var confirmingClear = false

    init(model: DashboardModel) {
        self.model = model
        _address = State(initialValue: model.config?.baseURL.absoluteString ?? "")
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
                    SecureField(model.hasKey ? "Key saved. Type to replace it" : "Optional", text: $newKey)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if model.hasKey {
                        Toggle("Remove saved key", isOn: $removeKey)
                    }
                } header: {
                    Text("Access key")
                } footer: {
                    Text("Kept in this iPhone's Keychain only and sent to the server as k=. Leave empty if the server doesn't use one.")
                }

                Section {
                    Toggle("Page handles safe areas", isOn: $model.pageHandlesSafeAreas)
                } header: {
                    Text("Display")
                } footer: {
                    Text("On: the dashboard fills the whole screen and keeps its own content clear of the camera and system bars. Turn on only when the page supports it. Off: Lab Ops keeps the dashboard inside the safe area.")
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
                        model.showProbe()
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
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.config != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                }
            }
            .confirmationDialog("Clear website data?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) {
                    Task { await model.clearWebsiteData() }
                }
            } message: {
                Text("You'll need to pair or sign in again where the dashboard asks for it.")
            }
        }
        .interactiveDismissDisabled(model.config == nil)
    }

    private func save() {
        let change: DashboardModel.KeyChange =
            !newKey.isEmpty ? .set(newKey) : (removeKey ? .remove : .keep)
        if let message = model.applySettings(address: address, key: change) {
            error = message
        } else {
            newKey = ""
            dismiss()
        }
    }
}
