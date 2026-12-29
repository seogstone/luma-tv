import SwiftUI

struct ProviderForm: View {
    @EnvironmentObject var session: Session
    @State private var kind: Service.Kind = .xtream
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var epg = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Picker("Service type", selection: $kind) {
                    ForEach(Service.Kind.allCases, id: \.self) { kind in Text(kind.rawValue) }
                }
                .pickerStyle(.segmented)
                .onChange(of: kind) { address = ""; error = nil }
                if kind == .xtream {
                    TextField("HTTPS server address", text: $address).keyboardType(.URL)
                    TextField("Username", text: $username).textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password)
                } else {
                    SecureField("HTTPS playlist URL", text: $address).keyboardType(.URL)
                }
                SecureField("HTTPS XMLTV URL (optional)", text: $epg).keyboardType(.URL)
            } header: { Text("TV service") } footer: {
                Text("Only use an authorised service. Your local login stays in this iPhone’s Keychain and goes directly to your provider over HTTPS.")
            }
            if let error { Text(error).foregroundStyle(.orange) }
            Section {
                Button("Connect") {
                    do {
                        let source = try Service(kind: kind, address: address, username: username, password: password, epg: epg)
                        session.select(.local, service: source)
                    } catch { self.error = session.message(error) }
                }
                .disabled(address.isEmpty)
                .accessibilityIdentifier("connect")
            } footer: {
                if session.library.service != nil { Text("Connecting a different service replaces the saved local login and its favourites. Linked profiles stay on this iPhone.") }
            }
        }
        .privacySensitive().autocorrectionDisabled().textInputAutocapitalization(.never)
        .navigationTitle("Sign in")
    }
}

struct ProfileList: View {
    @EnvironmentObject var session: Session
    @State private var code = ""
    @State private var pending: PendingLink?
    @State private var attempt: Task<Void, Never>?
    @State private var error: String?
    @State private var removal: Selection?
    @State private var offlineRemoval: Selection?

    var body: some View {
        Form {
            if session.library.service != nil || !session.library.profiles.isEmpty {
                Section("On this iPhone") {
                    ForEach(session.library.profiles) { profile in
                        saved(profile.name, .profile(profile.id))
                    }
                    if session.library.service != nil { saved("Local TV service", .local) }
                }.disabled(attempt != nil || session.syncing)
            }
            Section {
                if let pending {
                    Text("Check both words").font(.headline)
                    Text(pending.phrase).font(.title.bold()).foregroundStyle(.tint)
                    Text("Approve only if both words match in Luma Profiles. Then return here.")
                    Link("Open Luma Profiles", destination: URL(string: "https://luma.grwst.one")!)
                    HStack {
                        ProgressView()
                        Text("Waiting for approval")
                        Spacer()
                        Text(pending.expiresAt, style: .timer).monospacedDigit()
                    }
                    Button("Cancel link", role: .cancel, action: cancel)
                } else {
                    Link("Open Luma Profiles", destination: URL(string: "https://luma.grwst.one")!)
                    SecureField("Six-digit code", text: $code)
                        .textContentType(.oneTimeCode).keyboardType(.numberPad)
                        .onChange(of: code) { code = String(code.filter { $0.isASCII && $0.isNumber }.prefix(6)) }
                        .disabled(attempt != nil)
                    Button(action: link) {
                        HStack {
                            Text("Link a profile")
                            if attempt != nil { ProgressView() }
                        }
                    }
                    .disabled(code.count != 6 || attempt != nil || session.syncing)
                }
            } header: { Text("Link a profile") } footer: {
                Text("An invited household member can get a code at luma.grwst.one. Linking sends the code, a random installation ID and the device label “iPhone” to Luma Profiles. The approved viewer’s service and preferences will load here.")
            }
            if let error { Text(error).foregroundStyle(.orange) }
            if let offlineRemoval {
                Button("Forget on iPhone only", role: .destructive) { remove(offlineRemoval, local: true) }
                Text("This leaves the device approval active online. Revoke it in Luma Profiles.").font(.footnote)
            }
            NavigationLink("Sign in with Xtream or M3U") { ProviderForm() }
        }
        .privacySensitive()
        .navigationTitle("Profiles")
        .onDisappear(perform: cancel)
        .confirmationDialog("Remove this login from the iPhone?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { choice in
            Button(choice == .local ? "Sign out" : "Unlink profile", role: .destructive) { remove(choice) }
        }
    }

    private func saved(_ name: String, _ choice: Selection) -> some View {
        HStack {
            Button { session.select(choice) } label: {
                HStack {
                    Text(name)
                    Spacer()
                    if session.library.selection == choice { Image(systemName: "checkmark") }
                }.contentShape(Rectangle())
            }
            Button(role: .destructive) { removal = choice } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Remove " + name)
        }
        .buttonStyle(.borderless)
    }

    private func remove(_ choice: Selection, local: Bool = false) {
        Task {
            do {
                try await session.remove(choice, locallyOnly: local)
                error = nil
                offlineRemoval = nil
            } catch {
                self.error = session.message(error)
                if case .profile = choice { offlineRemoval = choice }
            }
        }
    }

    private func link() {
        error = nil
        let submitted = code
        code = ""
        attempt = Task {
            defer { if !Task.isCancelled { attempt = nil; pending = nil } }
            do {
                try session.save { _ in } // Persist the random installation ID before requesting approval.
                let challenge = try await session.profiles.start(code: submitted, device: "iPhone",
                    installation: session.library.installation)
                try Task.checkCancellation()
                pending = challenge
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(4))
                    guard UIApplication.shared.applicationState == .active else { continue }
                    do {
                        if let grant = try await session.profiles.poll(challenge) {
                            try Task.checkCancellation()
                            try session.link(grant)
                            return
                        }
                    } catch ProfileError.connection {
                        // Switching back from Safari can briefly interrupt the network.
                        guard Date() < challenge.expiresAt else { throw ProfileError.expired }
                    }
                }
            } catch { if !Task.isCancelled { self.error = session.message(error) } }
        }
    }

    private func cancel() {
        attempt?.cancel()
        attempt = nil
        pending = nil
    }
}
