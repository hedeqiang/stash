import CloudKit
import Security

extension ShelfSync {
    /// Read only the current signature. Constructing CKContainer without its
    /// entitlement can raise an Objective-C exception, even on an opt-in screen.
    public static func supportsCloudKit(containerIdentifier: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String]
        else { return false }
        return containers.contains(containerIdentifier) && services.contains("CloudKit")
    }
}

/// Access is deferred until explicit opt-in. In particular CKContainer must never be created
/// in an unsigned or ad-hoc build, as the framework raises an Objective-C exception there.
actor PrivateCloud: SyncService {
    private static let type = "StashItem"
    private let containerIdentifier: String
    private let zone = CKRecordZone.ID(zoneName: "StashShelf", ownerName: CKCurrentUserDefaultName)
    private var session: (container: CKContainer, account: String)?

    init(containerIdentifier: String) { self.containerIdentifier = containerIdentifier }

    func connect(previousAccount: String?) async throws -> String {
        session = nil
        guard ShelfSync.supportsCloudKit(containerIdentifier: containerIdentifier) else { throw SyncError.entitlement }
        let container = CKContainer(identifier: containerIdentifier)
        guard try await container.accountStatus() == .available else { throw SyncError.account }
        let account = try await container.userRecordID().recordName
        if let previousAccount, previousAccount != account { throw SyncError.accountChanged }
        let db = container.privateCloudDatabase
        do {
            _ = try await db.recordZone(for: zone)
        } catch let error as CKError where [.zoneNotFound, .unknownItem, .userDeletedZone].contains(error.code) {
            guard previousAccount == nil else { throw SyncError.lostZone }
            guard try await container.userRecordID().recordName == account else { throw SyncError.accountChanged }
            _ = try await db.save(CKRecordZone(zoneID: zone))
        }
        session = (container, account)
        return account
    }

    func currentAccount() async throws -> String {
        guard let session else { throw SyncError.account }
        return try await session.container.userRecordID().recordName
    }

    private func encode(_ record: CKRecord) -> Data {
        let archive = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archive)
        archive.finishEncoding()
        return archive.encodedData
    }

    private func decode(_ data: Data, for id: CKRecord.ID) throws -> CKRecord {
        let reader = try NSKeyedUnarchiver(forReadingFrom: data)
        defer { reader.finishDecoding() }
        guard let record = CKRecord(coder: reader), record.recordID == id, record.recordType == Self.type
        else { throw SyncError.invalid }
        return record
    }

    func changes(after cursor: Data?, known: [String: Data], staging: URL) async throws -> ChangePage {
        guard let session else { throw SyncError.account }
        let database = session.container.privateCloudDatabase
        let token = try cursor.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        do {
            // Fetch metadata before assets so our own recent uploads don't download again.
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token,
                                                            desiredKeys: ["removed"], resultsLimit: 80)
            var changes = [RemoteChange]()
            var fetch = [CKRecord.ID]()
            for (id, result) in page.modificationResultsByID {
                let record = try result.get().record
                guard record.recordType == Self.type else { continue }
                if let saved = known[id.recordName], !saved.isEmpty,
                   try decode(saved, for: id).recordChangeTag == record.recordChangeTag { continue }
                fetch.append(id)
            }
            if !fetch.isEmpty {
                try await checkAccount(session.account)
                let records = try await database.records(for: fetch)
                for id in fetch.sorted(by: { $0.recordName < $1.recordName }) {
                    guard let result = records[id] else { throw SyncError.invalid }
                    let record = try result.get()
                    let key = try SyncKey(name: id.recordName)
                    guard let removed: Int = record["removed"] else { throw SyncError.invalid }
                    var item: SyncItem?
                    if removed == 0 {
                        guard let header: Data = record["manifest"] else { throw SyncError.invalid }
                        let manifest = try PropertyListDecoder().decode(AssetPack.Manifest.self, from: header)
                        let assets: [CKAsset] = record["assets"] ?? []
                        let urls = assets.compactMap(\.fileURL)
                        guard urls.count == assets.count else { throw SyncError.invalid }
                        item = try AssetPack(manifest: manifest, urls: urls).unpack(key, at: staging)
                    }
                    changes.append(RemoteChange(key: key, revision: encode(record), item: item))
                }
            }
            for removed in page.deletions where removed.recordType == Self.type {
                let key = try SyncKey(name: removed.recordID.recordName)
                changes.append(RemoteChange(key: key, revision: Data(), item: nil))
            }
            let next = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
            return ChangePage(cursor: next, changes: changes, more: page.moreComing)
        } catch let error as CKError where error.code == .changeTokenExpired {
            throw SyncError.staleCursor
        }
    }

    func save(_ batch: [PendingWrite], staging: URL) async throws -> [String: Data] {
        guard let session else { throw SyncError.account }
        let database = session.container.privateCloudDatabase
        var records = [CKRecord]()
        for write in batch {
            let id = CKRecord.ID(recordName: write.key.name, zoneID: zone)
            let record: CKRecord
            if let expected = write.expected, !expected.isEmpty { record = try decode(expected, for: id) }
            else { record = CKRecord(recordType: Self.type, recordID: id) }
            if let item = write.item {
                guard let fingerprint = write.fingerprint else { throw SyncError.invalid }
                let pack = try AssetPack.pack(item, at: staging, matching: fingerprint)
                record["removed"] = 0
                record["manifest"] = try PropertyListEncoder().encode(pack.manifest)
                record["assets"] = pack.urls.isEmpty ? nil : pack.urls.map(CKAsset.init(fileURL:))
            } else {
                record["removed"] = 1
                record["manifest"] = nil
                record["assets"] = nil
            }
            records.append(record)
        }
        do {
            // A single recording may take minutes to stage. Check again at the
            // network boundary rather than relying on the start-of-batch account.
            try await checkAccount(session.account)
            let result = try await database.modifyRecords(saving: records, deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged, atomically: true)
            var versions = [String: Data]()
            for (id, value) in result.saveResults {
                versions[id.recordName] = encode(try value.get())
            }
            return versions
        } catch let error as CKError {
            let codes = (error.partialErrorsByItemID ?? [:]).values.compactMap { ($0 as? CKError)?.code }
            if error.code == .serverRecordChanged || codes.contains(.serverRecordChanged) ||
                error.code == .batchRequestFailed { throw SyncError.conflict }
            throw error
        }
    }
}
