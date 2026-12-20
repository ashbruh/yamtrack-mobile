import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model

    enum Method: String, CaseIterable, Identifiable {
        case password = "Password"
        case token = "Token"
        var id: String { rawValue }
    }

    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var token = ""
    @State private var method: Method = .password
    @State private var isWorking = false
    @State private var errorText: String?
    @State private var serverStatus: ServerStatus = .unknown
    @State private var showAdvanced = false
    @State private var headerName = ""
    @State private var headerValue = ""
    @FocusState private var focus: Field?

    enum Field { case address, username, password, token }

    enum ServerStatus: Equatable {
        case unknown, checking, ok(String), failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                VStack(spacing: 14) {
                    serverField
                    Picker("Sign in with", selection: $method) {
                        ForEach(Method.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if method == .password {
                        field("Username", text: $username, symbol: "person", field: .username)
                            .textContentType(.username)
                        secureField
                    } else {
                        field("Yamtrack user token", text: $token, symbol: "key", field: .token)
                        Text("Use this if you sign in to Yamtrack with SSO. Find the token in Yamtrack → Settings → Integrations (the token in your calendar/webhook URLs).")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.opacity)
                    }

                    Button(action: signIn) {
                        HStack {
                            if isWorking { ProgressView().tint(.white) }
                            Text(isWorking ? "Signing In…" : "Sign In").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canSubmit || isWorking)

                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Extra HTTP header sent with every request (for proxies that need one).")
                                .font(.caption).foregroundStyle(.secondary)
                            TextField("Header name", text: $headerName)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                            TextField("Header value", text: $headerValue)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                        }
                        .padding(.top, 8)
                    }
                    .font(.subheadline)
                    .tint(.secondary)
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 40)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(LoginBackground())
        .onAppear {
            address = model.serverAddress
            let headers = model.extraHeaders
            if let first = headers.first { headerName = first.key; headerValue = first.value; showAdvanced = true }
        }
        .animation(.default, value: errorText)
        .animation(.default, value: method)
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image("Logo")
                .resizable()
                .frame(width: 88, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .accentColor.opacity(0.5), radius: 24, y: 8)
            Text("Yamtrack").font(.largeTitle.weight(.bold))
            Text("Track your shows, movies and anime.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var serverField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "server.rack").foregroundStyle(.secondary).frame(width: 22)
                TextField("Yamtrack address, e.g. yamtrack.example.com", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .address)
                    .submitLabel(.next)
                    .onSubmit { checkServer(); focus = method == .password ? .username : .token }
                statusIcon
            }
            .padding(12)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onChange(of: focus) { old, new in
                if old == .address && new != .address { checkServer() }
            }
            switch serverStatus {
            case .ok(let text):
                Text(text).font(.caption).foregroundStyle(.green)
            case .failed(let text):
                Text(text).font(.caption).foregroundStyle(.orange)
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch serverStatus {
        case .checking: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .unknown: EmptyView()
        }
    }

    private func field(_ title: String, text: Binding<String>, symbol: String, field: Field) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            TextField(title, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: field)
                .submitLabel(field == .token ? .go : .next)
                .onSubmit { if field == .username { focus = .password } else { signIn() } }
        }
        .padding(12)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var secureField: some View {
        HStack {
            Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 22)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($focus, equals: .password)
                .submitLabel(.go)
                .onSubmit(signIn)
        }
        .padding(12)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var canSubmit: Bool {
        guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return method == .password ? (!username.isEmpty && !password.isEmpty) : !token.isEmpty
    }

    private func applyHeaders() {
        let name = headerName.trimmingCharacters(in: .whitespaces)
        model.extraHeaders = name.isEmpty ? [:] : [name: headerValue]
    }

    private func checkServer() {
        let current = address
        guard !current.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        applyHeaders()
        serverStatus = .checking
        Task {
            do {
                let (_, ping) = try await model.probe(address: current)
                guard current == address else { return }
                let version = ping.yamtrackVersion.map { "Yamtrack \($0)" } ?? "Yamtrack"
                serverStatus = .ok("Connected to \(version) · API \(ping.apiVersion ?? "?")")
            } catch {
                guard current == address else { return }
                serverStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func signIn() {
        guard canSubmit, !isWorking else { return }
        focus = nil
        errorText = nil
        isWorking = true
        applyHeaders()
        Task {
            defer { isWorking = false }
            do {
                if method == .password {
                    try await model.signIn(address: address, username: username, password: password)
                } else {
                    try await model.signIn(address: address, userToken: token.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } catch {
                Haptics.error()
                errorText = error.localizedDescription
            }
        }
    }
}

struct LoginBackground: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            LinearGradient(colors: [Color.accentColor.opacity(0.35), .clear],
                           startPoint: .topLeading, endPoint: .center)
            RadialGradient(colors: [Color.pink.opacity(0.25), .clear],
                           center: .bottomTrailing, startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}
