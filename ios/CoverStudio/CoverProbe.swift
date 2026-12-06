import SwiftUI
import CoreNFC
import PhotosUI
import UniformTypeIdentifiers

@main
struct CoverStudioApp: App {
    @StateObject private var probe = CoverProbe()
    @StateObject private var transfer = RecordedCoverTransfer()
    @StateObject private var cloud = CoverCloud()
    var body: some Scene {
        WindowGroup {
            CoverStudioView(probe: probe, transfer: transfer, cloud: cloud)
                .onOpenURL { url in Task { await cloud.pair(url.absoluteString) } }
        }
    }
}

/// All state and Core NFC callbacks are serialized on the main queue.
/// This probe has no write, lock, password, custom-command, network or BLE API.
final class CoverProbe: NSObject, ObservableObject, NFCTagReaderSessionDelegate {
    @Published private(set) var status = "Pronta per la lettura"
    @Published private(set) var result = ""
    @Published private(set) var busy = false
    private var reader: NFCTagReaderSession?
    private var report: [String: Any] = [:]
    private var connected = false
    private var terminal = false

    private var reportURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cover-nfc-last-scan.json")
    }

    override init() {
        super.init()
        if let data = try? Data(contentsOf: reportURL), let text = String(data: data, encoding: .utf8) {
            result = text
            status = "Ultimo risultato salvato; premi Leggi cover NFC per una nuova lettura"
        }
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !busy else { return }
        guard NFCTagReaderSession.readingAvailable else {
            status = "NFC non disponibile su questo dispositivo"
            return
        }
        report = ["schema": 1, "probe_version": "1.1", "scan_id": UUID().uuidString,
                  "started_at": Self.now(), "requested_model": "SN3G-31-V200",
                  "model_verified": false, "read_only": true, "phase": "scanning",
                  "polling": ["ISO14443", "ISO15693", "ISO18092:12FC"]]
        connected = false
        terminal = false
        result = ""
        busy = true
        status = "Avvicina l’antenna NFC dell’iPhone alla cover"
        guard let session = NFCTagReaderSession(pollingOption: [.iso14443, .iso15693, .iso18092], delegate: self, queue: .main) else {
            busy = false
            report["phase"] = "session_unavailable"
            save()
            status = "Impossibile creare la sessione NFC"
            return
        }
        reader = session
        session.alertMessage = "Avvicina la parte superiore dell’iPhone al display della cover. Lettura senza modifiche."
        save()
        session.begin()
    }

    func cancel() {
        reader?.invalidate()
    }

    func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {
        guard reader === session else { return }
        status = "NFC attivo: tieni la cover ferma vicino all’antenna"
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        guard reader === session else { return }
        busy = false
        reader = nil
        if !terminal {
            report["phase"] = connected ? "interrupted_after_detection" : "no_completed_read"
            report["session_error"] = Self.errorInfo(error)
            report["finished_at"] = Self.now()
            save()
            status = "Lettura interrotta: \(error.localizedDescription). Puoi riprovare."
        }
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard reader === session, !connected, !terminal else { return }
        guard tags.count == 1, let tag = tags.first else {
            session.alertMessage = "Rilevati più tag: avvicina soltanto la cover."
            session.restartPolling()
            return
        }
        connected = true
        report["phase"] = "detected"
        switch tag {
        case .iso15693(let value):
            report["technology"] = "ISO15693"
            report["uid_api_hex"] = value.identifier.hex
            report["uid_api_reversed_hex"] = Data(value.identifier.reversed()).hex
            report["manufacturer_code"] = value.icManufacturerCode
            report["ic_serial_hex"] = value.icSerialNumber.hex
        case .iso7816(let value):
            report["technology"] = "ISO7816"
            report["uid_api_hex"] = value.identifier.hex
            report["selected_aid"] = value.initialSelectedAID
            report["historical_bytes_hex"] = value.historicalBytes?.hex ?? NSNull()
            report["application_data_hex"] = value.applicationData?.hex ?? NSNull()
        case .miFare(let value):
            report["technology"] = "MIFARE"
            report["uid_api_hex"] = value.identifier.hex
            report["family_raw"] = value.mifareFamily.rawValue
        case .feliCa(let value):
            report["technology"] = "FeliCa"
            report["idm_hex"] = value.currentIDm.hex
            report["system_code_hex"] = value.currentSystemCode.hex
        @unknown default:
            report["technology"] = "Unknown"
        }
        save()
        session.connect(to: tag) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.reader === session, !self.terminal else { return }
                if let error {
                    self.report["connect_error"] = Self.errorInfo(error)
                    self.finish(session, message: "Tag rilevato; collegamento non riuscito", phase: "connect_failed")
                    return
                }
                self.report["connected"] = true
                if case .iso15693(let value) = tag {
                    self.readSystemInfo(value, session: session)
                } else if case .iso7816(let value) = tag {
                    self.readNDEFMetadata(value, session: session)
                } else if case .miFare(let value) = tag {
                    self.readNDEFMetadata(value, session: session)
                } else {
                    self.finish(session, message: "Identità NFC letta", phase: "identity_read")
                }
            }
        }
    }

    private func readNDEFMetadata(_ tag: NFCNDEFTag, session: NFCTagReaderSession) {
        status = "Identità rilevata: leggo i metadati NDEF"
        tag.queryNDEFStatus { [weak self] ndefStatus, capacity, error in
            DispatchQueue.main.async {
                guard let self, self.reader === session, !self.terminal else { return }
                if let error {
                    self.report["ndef_status_error"] = Self.errorInfo(error)
                    self.finish(session, message: "Identità letta · NDEF non disponibile", phase: "identity_read")
                    return
                }
                self.report["ndef_status_raw"] = ndefStatus.rawValue
                self.report["ndef_capacity_bytes"] = capacity
                guard ndefStatus != .notSupported else {
                    self.finish(session, message: "Identità letta · NDEF non supportato", phase: "identity_read")
                    return
                }
                // Identity-only diagnostic: never request an unbounded payload.
                guard capacity <= 65536 else {
                    self.report["ndef_read_skipped"] = "capacity_exceeds_probe_limit"
                    self.finish(session, message: "Identità e capacità NDEF lette", phase: "identity_read")
                    return
                }
                self.save()
                tag.readNDEF { [weak self] message, error in
                    DispatchQueue.main.async {
                        guard let self, self.reader === session, !self.terminal else { return }
                        if let error {
                            self.report["ndef_read_error"] = Self.errorInfo(error)
                        } else if let message {
                            self.report["ndef_record_count"] = message.records.count
                            self.report["ndef_message_bytes"] = message.length
                            self.report["ndef_records"] = message.records.prefix(32).map { record -> [String: Any] in
                                ["tnf": record.typeNameFormat.rawValue,
                                 "type_hex": record.type.hex,
                                 "identifier_hex": record.identifier.hex,
                                 "payload_bytes": record.payload.count,
                                 "payload_hex": Data(record.payload.prefix(4096)).hex,
                                 "payload_truncated": record.payload.count > 4096]
                            }
                        } else {
                            self.report["ndef_message_absent"] = true
                        }
                        self.finish(session, message: "Identità e lettura NDEF completate", phase: "ndef_read_finished")
                    }
                }
            }
        }
    }

    private func readSystemInfo(_ tag: NFCISO15693Tag, session: NFCTagReaderSession) {
        status = "Cover rilevata: leggo le informazioni del chip"
        tag.getSystemInfo(requestFlags: [.highDataRate], resultHandler: { [weak self] response in
            DispatchQueue.main.async {
                guard let self, self.reader === session, !self.terminal else { return }
                var limit = 8
                switch response {
                case .failure(let error):
                    self.report["system_info_error"] = Self.errorInfo(error)
                case .success(let info):
                    // -1 from Core NFC means absent, never a real chip parameter.
                    self.report["system_info"] = ["uid_response_hex": info.uniqueIdentifier.hex,
                        "dsfid": Self.known(info.dataStorageFormatIdentifier), "afi": Self.known(info.applicationFamilyIdentifier),
                        "block_size": Self.known(info.blockSize), "block_count": Self.known(info.totalBlocks),
                        "ic_reference": Self.known(info.icReference)]
                    if info.totalBlocks > 0 { limit = min(8, info.totalBlocks) }
                }
                self.save()
                self.readBlock(tag, session: session, index: 0, limit: limit)
            }
        })
    }

    private func readBlock(_ tag: NFCISO15693Tag, session: NFCTagReaderSession, index: Int, limit: Int) {
        guard reader === session, !terminal else { return }
        guard tag.isAvailable else {
            finish(session, message: "Identità letta · lettura parziale", phase: "read_partial")
            return
        }
        guard index < limit else {
            let count = (report["blocks_hex"] as? [String: String])?.count ?? 0
            finish(session, message: "Identità letta · \(count) blocchi disponibili", phase: "read_finished")
            return
        }
        status = "Lettura blocco \(index + 1) di \(limit)"
        tag.readSingleBlock(requestFlags: [.highDataRate], blockNumber: UInt8(index)) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self, self.reader === session, !self.terminal else { return }
                if let error {
                    var errors = self.report["block_errors"] as? [String: Any] ?? [:]
                    errors[String(index)] = Self.errorInfo(error)
                    self.report["block_errors"] = errors
                    // Preserve partial data and stop when the tag or connection is lost.
                    if !tag.isAvailable {
                        self.finish(session, message: "Identità letta · lettura parziale", phase: "read_partial")
                        return
                    }
                } else {
                    var blocks = self.report["blocks_hex"] as? [String: String] ?? [:]
                    blocks[String(index)] = data.hex
                    self.report["blocks_hex"] = blocks
                }
                self.save()
                self.readBlock(tag, session: session, index: index + 1, limit: limit)
            }
        }
    }

    private func finish(_ session: NFCTagReaderSession, message: String, phase: String) {
        guard reader === session, !terminal else { return }
        terminal = true
        report["phase"] = phase
        report["finished_at"] = Self.now()
        save()
        status = message
        session.alertMessage = message
        session.invalidate()
        // Keep the button disabled until Core NFC confirms invalidation.
    }

    private func save() {
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: reportURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            result = String(data: data, encoding: .utf8) ?? ""
        } catch {
            status = "Errore nel salvataggio della diagnosi: \(error.localizedDescription)"
        }
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
    private static func known(_ value: Int) -> Any { value >= 0 ? value as Any : NSNull() }
    private static func errorInfo(_ error: Error) -> [String: Any] {
        let e = error as NSError
        var item: [String: Any] = ["domain": e.domain, "code": e.code, "message": e.localizedDescription]
        if let response = e.userInfo[NFCISO15693TagResponseErrorKey] as? NSNumber {
            item["iso15693_response_code"] = response
        }
        return item
    }
}

private extension Data {
    var hex: String { map { String(format: "%02X", $0) }.joined() }
}
