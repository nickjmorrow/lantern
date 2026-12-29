import LightsKit
import SharedUI
import SwiftUI

/// Where the lights service is, and this device's token for it.
struct ServerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var token = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionLabel("Address")
                TextField("http://…", text: $url)
                    .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                #endif
                    .fieldSurface(error: url.isEmpty || URL(string: url)?.scheme != nil ? nil : "An address starts with http:// or https://.")
                SectionLabel("Token").padding(.top, Space.s)
                SecureField("This device's token", text: $token).fieldSurface()
                Text("\(Brand.name) talks to its own small service beside the bridge, on the home network or over Tailscale. The token stays in the Keychain.")
                    .textRole(.footnote)
                    .foregroundStyle(ThemeColor.dim)
                HStack(spacing: Space.s) {
                    Image(systemName: model.link == .live ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(model.link == .live ? ThemeColor.done : ThemeColor.warning)
                        .accessibilityHidden(true)
                    Text(status).textRole(.secondary).foregroundStyle(ThemeColor.text)
                }
                .padding(.top, Space.s)
            }
            .padding(Space.l)
        }
        .navigationTitle("Server")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .sheetActions(doneTitle: "Save", doneDisabled: URL(string: url)?.scheme == nil, onCancel: { dismiss() }) {
                model.saveConnection(url: url.trimmingCharacters(in: .whitespaces), token: token.trimmingCharacters(in: .whitespaces))
                dismiss()
            }
            .onAppear {
                url = model.serverURL
                token = model.token
            }
    }

    private var status: String {
        switch model.link {
        case .live: model.home?.bridgeOnline == false ? "Connected, but the bridge isn't answering." : "Connected."
        case .connecting: "Connecting…"
        case let .failed(why): why
        }
    }
}
