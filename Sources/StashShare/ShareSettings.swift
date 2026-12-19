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

    private var hasSavedKeys: Bool { !store.saved.bucket.isEmpty && store.saved.account == draft.account }

    var body: some View {
        Section {
            Toggle(shareText("Share files with a link", "通过链接分享文件"), isOn: Binding(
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
            TextField(shareText("Endpoint", "接口地址"), text: $draft.endpoint,
                      prompt: Text("https://<account>.r2.cloudflarestorage.com"))
            TextField(shareText("Bucket", "存储桶"), text: $draft.bucket, prompt: Text("my-private-bucket"))
            TextField(shareText("Region", "区域"), text: $draft.region, prompt: Text("auto"))
            SecureField(shareText("Access key ID", "访问密钥 ID"), text: $access,
                        prompt: Text(hasSavedKeys ? shareText("Saved · leave blank to keep", "已保存 · 留空保持不变")
                                                  : shareText("Bucket-scoped key", "仅限此桶的密钥")))
            SecureField(shareText("Secret key", "私有密钥"), text: $secret,
                        prompt: Text(hasSavedKeys ? shareText("Saved · leave blank to keep", "已保存 · 留空保持不变")
                                                  : shareText("Stored in Keychain", "保存到钥匙串")))
            TextField(shareText("Short links", "短链接"), text: $draft.worker,
                      prompt: Text(shareText("Optional R2 Worker origin", "可选，R2 Worker 地址")))
            HStack {
                if feedback.isEmpty && hasChanges {
                    Text(shareText("Unsaved changes", "有未保存的修改")).foregroundStyle(.orange)
                } else {
                    Text(feedback).foregroundStyle(.secondary)
                }
                Spacer()
                if !store.saved.bucket.isEmpty {
                    Button(shareText("Remove…", "移除…"), role: .destructive) { confirmRemove = true }
                }
                Button(shareText("Save", "保存")) { save() }.buttonStyle(.borderedProminent).disabled(!hasChanges)
            }
        } header: {
            Text(shareText("Link sharing", "链接分享"))
        } footer: {
            Text(shareText("Uploads only files you confirm, to your own S3 or R2 bucket. Keep the bucket private.",
                           "只上传你确认的文件，存到你自己的 S3 或 R2 存储桶。请保持存储桶私有。"))
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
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
