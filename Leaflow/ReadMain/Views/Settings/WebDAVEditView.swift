import SwiftUI

/// 新增/编辑一个 WebDAV 配置的表单
struct WebDAVEditView: View {
    @Environment(\.dismiss) private var dismiss

    let existing: WebDAVConfig?
    let onSave: (WebDAVConfig) -> Void

    @State private var name: String
    @State private var url: String
    @State private var username: String
    @State private var password: String
    @State private var directory: String
    @State private var showPassword = false

    @State private var isTesting = false
    @State private var testResult: TestResult?

    private enum TestResult {
        case success
        case failure(String)
    }

    init(existing: WebDAVConfig?, onSave: @escaping (WebDAVConfig) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _url = State(initialValue: existing?.url ?? "")
        _username = State(initialValue: existing?.username ?? "")
        _password = State(initialValue: existing?.password ?? "")
        _directory = State(initialValue: existing?.directory ?? "qireader")
    }

    private var canSave: Bool {
        !url.trimmingCharacters(in: .whitespaces).isEmpty
            && URL(string: url.trimmingCharacters(in: .whitespaces)) != nil
    }

    var body: some View {
        LFNavigationStack {
            Form {
                connectionSection
                testSection
            }
            .navigationTitle(existing == nil ? "添加 WebDAV" : "编辑 WebDAV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!canSave)
                }
            }
        }
    }

    private var connectionSection: some View {
        Section {
            TextField("名称（选填）", text: $name)
                .disableAutocorrection(true)

            TextField("服务器地址 https://...", text: $url)
                .font(.system(.body, design: .monospaced))
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)

            TextField("用户名", text: $username)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)

            HStack {
                if showPassword {
                    TextField("密码", text: $password)
                } else {
                    SecureField("密码", text: $password)
                }
                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .appThemeText(.tertiary)
                }
                .buttonStyle(.plain)
            }
            .disableAutocorrection(true)
            .textInputAutocapitalization(.never)

            TextField("备份目录", text: $directory)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
        } header: {
            Text("连接信息")
        } footer: {
            Text("地址为 WebDAV 根目录，备份文件将存放在其下的「\(directory.isEmpty ? "根目录" : directory)」中。密码以明文保存在本设备。")
        }
    }

    private var testSection: some View {
        Section {
            Button {
                testConnection()
            } label: {
                HStack {
                    Text("测试连接")
                    Spacer()
                    if isTesting { ProgressView() }
                }
            }
            .disabled(!canSave || isTesting)

            switch testResult {
            case .success:
                Label("连接成功", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            case .failure(let msg):
                Label(msg, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: - 操作

    private func buildConfig() -> WebDAVConfig {
        WebDAVConfig(
            id: existing?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespaces),
            url: url.trimmingCharacters(in: .whitespaces),
            username: username,
            password: password,
            directory: directory.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        )
    }

    private func testConnection() {
        isTesting = true
        testResult = nil
        let config = buildConfig()
        Task {
            do {
                let client = try WebDAVClient(config: config)
                try await client.testConnection()
                testResult = .success
            } catch {
                testResult = .failure(error.localizedDescription)
            }
            isTesting = false
        }
    }

    private func save() {
        onSave(buildConfig())
        dismiss()
    }
}
