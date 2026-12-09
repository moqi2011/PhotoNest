import SwiftUI

struct LoginView: View {
    let model: AppModel
    @State private var lan = ConnectionStore.addresses.lan
    @State private var wan = ConnectionStore.addresses.wan
    @State private var username = UserDefaults.standard.string(forKey: "account.username") ?? ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?

    enum Field { case lan, wan, username, password }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image("Logo")
                            .resizable()
                            .frame(width: 88, height: 88)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                        Text("PhotoNest").font(.largeTitle.bold())
                        Text("把照片备份到家里的服务器").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                }

                Section {
                    TextField("http://192.168.1.10:8080", text: $lan)
                        .focused($focus, equals: .lan)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .submitLabel(.next)
                        .onSubmit { focus = .wan }
                    TextField("https://photos.example.com:8443（可选）", text: $wan)
                        .focused($focus, equals: .wan)
                        .keyboardType(.URL)
                        .submitLabel(.next)
                        .onSubmit { focus = .username }
                } header: {
                    Text("服务器地址")
                } footer: {
                    Text("第一个填家里局域网的地址，第二个填外网地址。App 会自动选择能连上的那个。")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Section("账号") {
                    TextField("用户名", text: $username)
                        .focused($focus, equals: .username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("密码", text: $password)
                        .focused($focus, equals: .password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit { Task { await login() } }
                }

                Section {
                    Button {
                        Task { await login() }
                    } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView().padding(.trailing, 6) }
                            Text(busy ? "正在登录…" : "登录").bold()
                            Spacer()
                        }
                    }
                    .disabled(!canLogin)
                } footer: {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("第一次连接局域网时，系统会询问是否允许访问本地网络，请选“允许”。")
                    }
                }
            }
        }
    }

    private var canLogin: Bool {
        !busy && !(lan.isEmpty && wan.isEmpty) && !username.isEmpty && !password.isEmpty
    }

    private func login() async {
        guard canLogin else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await model.login(
                lan: lan.trimmingCharacters(in: .whitespaces), wan: wan.trimmingCharacters(in: .whitespaces),
                username: username.trimmingCharacters(in: .whitespaces), password: password)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
