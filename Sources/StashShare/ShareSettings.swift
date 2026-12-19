import Security
import SwiftUI

/// The public settings never contain a credential. A changed endpoint, bucket
/// or region gets a new Keychain account and requires explicit credential entry.
private enum StorageKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.stash.share",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    static func read(_ account: String) throws -> StorageKeys {
        var query = query(account)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let keys = try? JSONDecoder().decode(StorageKeys.self, from: data)
        else { throw ShareFailure.keychain }
        return keys
    }

    static func write(_ keys: StorageKeys, to account: String) throws {
        try keys.validate()
        let query = query(account)
        let data = try JSONEncoder().encode(keys)
        let updates = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ShareFailure.keychain }
    }

    static func erase(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ShareFailure.keychain }
    }
}

@MainActor @Observable
final class SharePreferences {
    private static let key = "Stash.Share.Configuration.v1"
    private(set) var saved: ShareConfiguration
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let value = try? JSONDecoder().decode(ShareConfiguration.self, from: data) {
            saved = value
        } else {
            saved = ShareConfiguration()
        }
    }

    func save(_ value: ShareConfiguration, keys: StorageKeys?) throws {
        try value.validate()
        if let keys {
            try StorageKeychain.write(keys, to: value.account)
        } else if saved.account != value.account || saved.bucket.isEmpty {
            throw ShareFailure.invalidKeys
        }
        if !saved.bucket.isEmpty, saved.account != value.account {
            try StorageKeychain.erase(saved.account)
        }
        defaults.set(try JSONEncoder().encode(value), forKey: Self.key)
        saved = value
    }

    /// Turn sharing on or off for the saved destination right away. The rest of the
    /// form still needs Save. Returns false when there is nothing saved yet.
    @discardableResult
    func setEnabled(_ value: Bool) throws -> Bool {
        guard !saved.bucket.isEmpty else { return false }
        var next = saved
        next.enabled = value
        try next.validate()
        defaults.set(try JSONEncoder().encode(next), forKey: Self.key)
        saved = next
        return true
    }

    func erase() throws {
        if !saved.bucket.isEmpty { try StorageKeychain.erase(saved.account) }
        defaults.removeObject(forKey: Self.key)
        saved = ShareConfiguration()
    }

    func keys() throws -> StorageKeys {
        try StorageKeychain.read(saved.account)
    }
}

typealias FormState<Value> = SwiftUI.State<Value>

struct ShareSettings: View {
    let store: SharePreferences
    @FormState var draft: ShareConfiguration
    @FormState private var access = ""
    @FormState private var secret = ""
    @FormState private var feedback = ""
    @FormState private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(shareText("Share via your private S3 or R2 bucket", "通过自己的 S3 或 R2 私有存储桶分享"), isOn: Binding(
                get: { draft.enabled }, set: { value in
                    draft.enabled = value
                    do {
                        if try store.setEnabled(value) {
                            feedback = value ? shareText("Sharing on", "已开启分享") : shareText("Sharing off", "已关闭分享")
                        } else if value {
                            feedback = shareText("Fill in the bucket and keys, then Save.", "请填写存储桶和密钥，然后保存。")
                        }
                    } catch { feedback = error.localizedDescription }
                }))
                .toggleStyle(.switch).font(.headline)
            Text(shareText("Only files you confirm are uploaded. Anyone with a link can download until expiry. Keep the bucket private and set a lifecycle rule to remove objects under stash/.",
                           "仅上传确认过的文件。持有链接的人可在到期前下载。请将存储桶设为私有，并设置生命周期规则清理 stash/ 下的对象。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text(shareText("Endpoint", "接口地址"))
                    TextField("https://<account>.r2.cloudflarestorage.com", text: $draft.endpoint)
                }
                GridRow {
                    Text(shareText("Bucket", "存储桶"))
                    HStack {
                        TextField("my-private-bucket", text: $draft.bucket)
                        Text(shareText("Region", "区域"))
                        TextField("auto", text: $draft.region).frame(width: 115)
                    }
                }
                GridRow {
                    Text(shareText("Access key ID", "访问密钥 ID"))
                    SecureField(shareText("Bucket-scoped key", "仅限此桶的访问密钥"), text: $access)
                }
                GridRow {
                    Text(shareText("Secret key", "私有密钥"))
                    SecureField(shareText("Stored in Keychain", "保存到钥匙串"), text: $secret)
                }
                GridRow {
                    Text(shareText("Short links", "短链接"))
                    TextField(shareText("Optional R2 Worker origin", "可选的 R2 Worker 地址"), text: $draft.worker)
                }
            }.textFieldStyle(.roundedBorder)
            Text(shareText("Use an HTTPS path-style S3 API endpoint. Leave both keys empty to keep the saved pair. Without a Worker, Stash creates a signed download URL.",
                           "请使用支持路径式访问的 HTTPS S3 地址。留空两项密钥以沿用已保存的凭据。未配置 Worker 时，使用预签名下载链接。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if !store.saved.bucket.isEmpty {
                    Button(shareText("Remove configuration", "移除配置"), role: .destructive) { confirmRemove = true }
                }
                if feedback.isEmpty && hasChanges {
                    Text(shareText("Unsaved changes", "有未保存的修改")).font(.caption).foregroundStyle(.orange)
                } else {
                    Text(feedback).font(.caption)
                }
                Spacer()
                Button(shareText("Save sharing settings", "保存分享设置")) { save() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .onChange(of: draft.account) { access = ""; secret = ""; feedback = "" }
        .onChange(of: [draft.worker, access, secret]) { feedback = "" }
        .alert(shareText("Delete these settings and keys?", "删除此配置及密钥？"), isPresented: $confirmRemove) {
            Button(shareText("Remove", "删除"), role: .destructive) {
                do {
                    try store.erase()
                    draft = store.saved
                    access = ""
                    secret = ""
                } catch { feedback = error.localizedDescription }
            }
            Button(shareText("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(shareText("Previously uploaded files remain in your bucket.", "此前上传的文件仍会保存在存储桶中。"))
        }
    }

    private var hasChanges: Bool {
        var current = draft
        current.enabled = store.saved.enabled
        return current != store.saved || !access.isEmpty || !secret.isEmpty
    }

    private func save() {
        do {
            let keys = access.isEmpty && secret.isEmpty ? nil : StorageKeys(access: access, secret: secret)
            try store.save(draft, keys: keys)
            access = ""
            secret = ""
            feedback = shareText("Saved", "已保存")
        } catch { feedback = error.localizedDescription }
    }
}
