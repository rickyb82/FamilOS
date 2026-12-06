import SwiftUI
import CoreNFC
import CryptoKit
import ImageIO

/// Replays one owner-specific, captured image transaction; logs real tag responses.
/// The capture resource is supplied privately at build time, never embedded in source.
final class RecordedCoverTransfer: NSObject, ObservableObject, NFCTagReaderSessionDelegate {
    private struct Command: Decodable {
        let rawHex: String
        let sha256: String
        let delayBeforeMs: Int
        enum CodingKeys: String, CodingKey {
            case rawHex = "raw_hex", sha256, delayBeforeMs = "delay_before_ms"
        }
    }
    private struct Fixture: Decodable {
        let expectedUIDHex: String
        let finalResponseSHA256: String
        let commands: [Command]
        let referencePNGBase64: String?
        let referenceWireSHA256: String?
        enum CodingKeys: String, CodingKey {
            case expectedUIDHex = "expected_uid_hex", finalResponseSHA256 = "final_response_sha256", commands
            case referencePNGBase64 = "reference_png_base64", referenceWireSHA256 = "reference_wire_sha256"
        }
    }
    @Published private(set) var busy = false
    @Published private(set) var available = false
    @Published private(set) var status = "Prova non configurata"
    @Published private(set) var progress = 0.0
    @Published private(set) var responses: [String] = []
    @Published private(set) var preparing = false
    @Published private(set) var codecReady = false
    @Published private(set) var preview: UIImage?
    @Published private(set) var encodedPreview: UIImage?
    @Published private(set) var hasCustomImage = false
    @Published private(set) var completed = false
    private var preparedWireSHA256: String?
    private var preparedRenderProfile: String?
    private var capturedCommands: [Data] = []
    @Published private(set) var framingImage: UIImage?
    @Published private(set) var framing = CoverFraming()
    @Published var showFraming = false
    private var flipExtractedRows = false
    private var fixture: Fixture?
    private var commands: [Data] = []
    private var reader: NFCTagReaderSession?
    private var terminal = false
    private var connected = false
    private var report: [String: Any] = [:]
    private var entries: [[String: Any]] = []
    private var idleTimerWasDisabled = false
    private var reportURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cover-nfc-last-transfer.json")
    }

    override init() {
        super.init()
        do {
            guard let url = Bundle.main.url(forResource: "RecordedCoverTransfer", withExtension: "json") else { return }
            let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
            guard fixture.expectedUIDHex.count == 14, fixture.commands.count == 28,
                  fixture.finalResponseSHA256.count == 64 else { return }
            var bytes: [Data] = []
            for item in fixture.commands {
                guard let data = Data(capturedHex: item.rawHex), (5...2048).contains(data.count),
                      (0...250).contains(item.delayBeforeMs),
                      Data(SHA256.hash(data: data)).captureHex.lowercased() == item.sha256.lowercased(),
                      NFCISO7816APDU(data: data) != nil else { return }
                bytes.append(data)
            }
            // Match the observed transfer: NDEF selection, initial vendor request, 26 image requests.
            guard bytes[0] == Data(capturedHex: "00A4040007D276000085010100"),
                  bytes[1].prefix(5) == Data(capturedHex: "004A000020"),
                  bytes.dropFirst(2).allSatisfy({ $0.prefix(4) == Data(capturedHex: "804A0000") }) else { return }
            self.fixture = fixture
            commands = bytes
            capturedCommands = bytes
            available = true
            status = "Pronta per reinviare la stessa immagine della prova"
            validateCodec(fixture)
        } catch {
            status = "Configurazione della prova non leggibile"
        }
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard available, !busy, !preparing, fixture != nil, NFCTagReaderSession.readingAvailable else { return }
        guard let session = NFCTagReaderSession(pollingOption: [.iso14443], delegate: self, queue: .main) else {
            status = "Sessione NFC non disponibile"
            return
        }
        entries = []
        responses = []
        progress = 0
        terminal = false
        connected = false
        busy = true
        completed = false
        reader = session
        idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        report = ["schema": 1, "test": hasCustomImage ? "custom_image_manual_framing" : "captured_same_image_transaction", "started_at": Self.now(),
                  "phase": "scanning", "command_count": commands.count,
                  "completion_criterion": "SW9000 and final response matching the owner-confirmed successful display refresh",
                  "display_completion_verified": false]
        if let preparedWireSHA256 { report["image_wire_sha256"] = preparedWireSHA256 }
        if let preparedRenderProfile { report["image_render_profile"] = preparedRenderProfile }
        report["app_build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        report["framing"] = ["zoom": framing.zoom, "rotation": framing.rotation, "offset_x": framing.offsetX, "offset_y": framing.offsetY]
        report["image_source"] = hasCustomImage ? "selected_image_manual_circle" : "captured_image"
        status = "Avvicina l’iPhone alla tua cover e tienilo fermo"
        session.alertMessage = "Tieni l’iPhone fermo sulla cover fino al termine dell’aggiornamento dell’immagine."
        save()
        session.begin()
    }

    func cancel() { reader?.invalidate() }

    func useGeneratedTest(margin: Int) {
        guard let url = Bundle.main.url(forResource: "TestCover", withExtension: "png"),
              let data = try? Data(contentsOf: url) else { return }
        prepareImageData(data, margin: margin, alreadyCircular: true, artworkScale: 1.10)
    }

    func prepareImageData(_ data: Data, margin: Int, alreadyCircular: Bool = false, artworkScale: CGFloat = 1, framing: CoverFraming = CoverFraming(), openEditor: Bool = true) {
        guard !busy, !preparing, codecReady else { return }
        preparing = true
        status = "Preparazione dell’immagine…"
        let template = capturedCommands
        let flip = flipExtractedRows
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { throw CoverImageCodec.Failure.invalidImage }
                let image = UIImage(cgImage: thumbnail)
                let crop = framing.constrained(image: image.size)
                let prepared = try CoverImageCodec.prepare(image, margin: 0, flipExtractedRows: flip, template: template, framing: crop)
                if let url = self?.reportURL.deletingLastPathComponent().appendingPathComponent("selected-cover.png"), let png = image.pngData() {
                    try? png.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.framingImage = image
                    self.framing = crop
                    self.persistFraming(crop)
                    self.acceptPrepared(prepared)
                    self.showFraming = openEditor
                }
            } catch {
                DispatchQueue.main.async {
                    self?.preparing = false
                    self?.status = "Immagine non leggibile: scegli un’immagine JPEG o PNG"
                }
            }
        }
    }

    private func persistFraming(_ framing: CoverFraming) {
        if let data = try? JSONEncoder().encode(framing) { UserDefaults.standard.set(data, forKey: "cover.framing") }
    }

    func applyFraming(_ requested: CoverFraming) {
        guard !busy, !preparing, let image = framingImage else { return }
        preparing = true
        showFraming = false
        let crop = requested.constrained(image: image.size)
        let flip = flipExtractedRows, template = capturedCommands
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try CoverImageCodec.prepare(image, margin: 0, flipExtractedRows: flip, template: template, framing: crop) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let prepared):
                    self.framing = crop
                    self.persistFraming(crop)
                    self.acceptPrepared(prepared)
                case .failure: self.preparing = false; self.status = "Preparazione immagine non riuscita"
                }
            }
        }
    }

    func useCapturedImage() {
        guard !busy, !preparing else { return }
        commands = capturedCommands
        preparedWireSHA256 = nil
        preparedRenderProfile = nil
        framingImage = nil
        preview = nil
        encodedPreview = nil
        hasCustomImage = false
        completed = false
        try? FileManager.default.removeItem(at: reportURL.deletingLastPathComponent().appendingPathComponent("selected-cover.png"))
        status = "Pronta per reinviare l’immagine campionata"
    }

    private func acceptPrepared(_ prepared: CoverImageCodec.Prepared) {
        commands = prepared.commands
        preparedWireSHA256 = CoverImageCodec.digest(prepared.wire)
        preparedRenderProfile = prepared.renderProfile
        completed = false
        preview = prepared.sourcePreview
        encodedPreview = prepared.preview
        hasCustomImage = true
        preparing = false
        status = "Immagine pronta · inquadratura scelta da te"
        // Only the prepared display-sized preview is kept in the app's own documents.
        if let png = prepared.preview.pngData() {
            let url = reportURL.deletingLastPathComponent().appendingPathComponent("cover-prepared-preview.png")
            try? png.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func validateCodec(_ fixture: Fixture) {
        guard let encoded = fixture.referencePNGBase64, let png = Data(base64Encoded: encoded),
              let image = UIImage(data: png), let expected = fixture.referenceWireSHA256 else { return }
        preparing = true
        let template = capturedCommands
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var match: CoverImageCodec.Prepared?
            var flipped = false
            for option in [false, true] {
                if let prepared = try? CoverImageCodec.prepare(image, margin: 0, flipExtractedRows: option, template: template, fitInsideCircle: false, capturedReference: true),
                   CoverImageCodec.digest(prepared.wire) == expected {
                    match = prepared
                    flipped = option
                    break
                }
            }
            var validation: [String: Any] = ["passed": match != nil, "flip_extracted_rows": flipped, "expected_wire_sha256": expected]
            if let match {
                validation["wire_sha256"] = CoverImageCodec.digest(match.wire)
                validation["first_literal_lzo_hex"] = (try? CoverImageCodec.literalLZO(match.wire.prefix(2000)))?.captureHex
                validation["largest_apdu"] = match.commands.map(\.count).max()
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.preparing = false
                self.codecReady = match != nil
                self.flipExtractedRows = flipped
                if match != nil {
                    let url = self.reportURL.deletingLastPathComponent().appendingPathComponent("selected-cover.png")
                    if let data = try? Data(contentsOf: url) {
                        let crop = UserDefaults.standard.data(forKey: "cover.framing").flatMap { try? JSONDecoder().decode(CoverFraming.self, from: $0) } ?? CoverFraming()
                        self.prepareImageData(data, margin: 0, framing: crop, openEditor: false)
                    }
                }
                if match == nil { self.status = "Verifica orientamento immagine non riuscita; resta disponibile l’immagine campionata" }
                let url = self.reportURL.deletingLastPathComponent().appendingPathComponent("cover-codec-validation.json")
                if let bytes = try? JSONSerialization.data(withJSONObject: validation, options: [.prettyPrinted, .sortedKeys]) {
                    try? bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
        }
    }

    func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {
        guard reader === session else { return }
        status = "NFC attivo · avvicina soltanto la cover"
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        guard reader === session else { return }
        reader = nil
        busy = false
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        if !terminal {
            report["phase"] = "interrupted"
            report["session_error"] = Self.error(error)
            report["finished_at"] = Self.now()
            status = "Prova interrotta: \(error.localizedDescription)"
            save()
        }
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard reader === session, !terminal, !connected else { return }
        guard tags.count == 1, let tag = tags.first else {
            session.alertMessage = "Avvicina soltanto la cover, lontano dal Flipper e da altri tag."
            session.restartPolling()
            return
        }
        guard case .iso7816(let card) = tag, let fixture,
              card.identifier.captureHex.uppercased() == fixture.expectedUIDHex.uppercased() else {
            fail(session, "Questa prova richiede la cover già identificata", phase: "target_mismatch")
            return
        }
        connected = true
        report["target_uid_hex"] = card.identifier.captureHex
        report["selected_aid"] = card.initialSelectedAID
        session.connect(to: tag) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.reader === session, !self.terminal else { return }
                if let error {
                    self.report["connect_error"] = Self.error(error)
                    self.fail(session, "Collegamento alla cover non riuscito", phase: "connect_failed")
                    return
                }
                self.report["phase"] = "sending"
                self.save()
                self.send(index: 0, card: card, session: session)
            }
        }
    }

    private func send(index: Int, card: NFCISO7816Tag, session: NFCTagReaderSession) {
        guard reader === session, !terminal, let fixture else { return }
        guard index < commands.count else { return }
        let command = commands[index]
        guard let apdu = NFCISO7816APDU(data: command) else {
            fail(session, "Comando della prova non valido", phase: "invalid_fixture")
            return
        }
        let delay = Double(fixture.commands[index].delayBeforeMs) / 1000
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.reader === session, !self.terminal else { return }
            guard card.isAvailable else {
                self.fail(session, "Collegamento perso durante l’invio", phase: "tag_lost")
                return
            }
            self.status = index == self.commands.count - 1
                ? "Aggiornamento del display · lascia l’iPhone fermo"
                : "Invio alla cover · \(index + 1) di \(self.commands.count)"
            session.alertMessage = self.status + ". Lascia l’iPhone fermo."
            let sentAt = Self.now()
            let start = ProcessInfo.processInfo.systemUptime
            card.sendCommand(apdu: apdu) { [weak self] response, sw1, sw2, error in
                DispatchQueue.main.async {
                    guard let self, self.reader === session, !self.terminal else { return }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    var entry: [String: Any] = ["index": index, "command_hex": command.captureHex,
                        "sent_at": sentAt, "response_received_at": Self.now(),
                        "response_elapsed_ms": elapsed, "response_hex": response.captureHex]
                    if let error { entry["error"] = Self.error(error) }
                    else { entry["sw1"] = sw1; entry["sw2"] = sw2 }
                    self.entries.append(entry)
                    self.responses.append("\(index + 1): \(error == nil ? String(format: "%02X%02X", sw1, sw2) : "errore") · \(response.count) byte · \(Int(elapsed)) ms")
                    self.report["responses"] = self.entries
                    self.progress = Double(index + 1) / Double(self.commands.count)
                    self.save()
                    if let error {
                        self.fail(session, "Risposta NFC interrotta: \(error.localizedDescription)", phase: "command_error")
                    } else if sw1 != 0x90 || sw2 != 0x00 {
                        self.fail(session, "Esito cover \(String(format: "%02X%02X", sw1, sw2)) al passaggio \(index + 1)", phase: "status_not_yet_supported")
                    } else if index == self.commands.count - 1 {
                        self.complete(session, finalResponse: response)
                    } else {
                        self.send(index: index + 1, card: card, session: session)
                    }
                }
            }
        }
    }

    private func complete(_ session: NFCTagReaderSession, finalResponse: Data) {
        guard reader === session, !terminal, let fixture else { return }
        let digest = Data(SHA256.hash(data: finalResponse)).captureHex.lowercased()
        guard digest == fixture.finalResponseSHA256.lowercased() else {
            report["unexpected_final_response_sha256"] = digest
            fail(session, "Risposta finale diversa da quella verificata: controlla il display", phase: "final_response_changed")
            return
        }
        terminal = true
        report["phase"] = "refresh_acknowledged"
        completed = true
        report["last_response_received_at"] = Self.now()
        report["finished_at"] = Self.now()
        report["final_response_matches_successful_refresh"] = true
        // The same connected session stays open throughout the final APDU wait.
        // No fixed post-response delay: this tag's last real reply took 20.77 s.
        save()
        status = "Aggiornamento completato · risposta finale della cover ricevuta"
        session.alertMessage = "Aggiornamento completato. Puoi allontanare l’iPhone."
        session.invalidate()
    }

    private func fail(_ session: NFCTagReaderSession, _ message: String, phase: String) {
        guard reader === session, !terminal else { return }
        terminal = true
        report["phase"] = phase
        report["finished_at"] = Self.now()
        status = message
        save()
        session.invalidate(errorMessage: message)
    }

    private func save() {
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: reportURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { status = "Salvataggio della diagnosi non riuscito: \(error.localizedDescription)" }
    }
    private static func now() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }
    private static func error(_ error: Error) -> [String: Any] {
        let value = error as NSError
        return ["domain": value.domain, "code": value.code, "message": value.localizedDescription]
    }
}

private extension Data {
    var captureHex: String { map { String(format: "%02X", $0) }.joined() }
    init?(capturedHex value: String) {
        let chars = Array(value.utf8)
        guard chars.count % 2 == 0 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var bytes = [UInt8]()
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let a = nibble(chars[i]), let b = nibble(chars[i + 1]) else { return nil }
            bytes.append(a * 16 + b)
        }
        self.init(bytes)
    }
}
