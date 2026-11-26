import SwiftUI
import Security
import ImageIO

struct CoverArtwork: Identifiable, Decodable {
    let id: String
    let title: String
    let prompt: String
    let style: String
    let created: Double
    let provider: String?
    let fallback_reason: String?
}

struct CoverJob: Decodable {
    let id: String
    let status: String
    let image_id: String?
    let error: String?
}

private struct CoverCredentials: Codable {
    let server: String
    let token: String
    let owner: String
}

private enum CoverKeychain {
    static let service = "com.familos.coverstudio.pairing"
    static func read() -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: "familos", kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess else { return nil }
        return data as? Data
    }
    static func save(_ data: Data) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "familos"]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CoverCloud.Failure.message("Impossibile salvare l’associazione in modo sicuro") }
        } else if status != errSecSuccess { throw CoverCloud.Failure.message("Impossibile aggiornare l’associazione") }
    }
    static func remove() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "familos"] as CFDictionary)
    }
}

@MainActor final class CoverCloud: ObservableObject {
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
    }
    @Published private(set) var owner = ""
    @Published private(set) var server = ""
    @Published private(set) var gallery: [CoverArtwork] = []
    @Published private(set) var generating = false
    @Published private(set) var loading = false
    @Published private(set) var pairing = false
    @Published var error = ""
    @Published private(set) var generationStatus = ""
    @Published private(set) var generatedImageID: String?
    private var token = ""
    private var activeJob: String?
    private var poller: Task<Void, Never>?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 90
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    var paired: Bool { !token.isEmpty }

    init() {
        if let data = CoverKeychain.read(), let c = try? JSONDecoder().decode(CoverCredentials.self, from: data) {
            server = c.server; token = c.token; owner = c.owner
            activeJob = UserDefaults.standard.string(forKey: "cover.activeJob")
        }
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard paired, let url = URL(string: server + "/api/cover/v1/mobile" + path) else { throw Failure.message("Associa prima l’app a FamilOS") }
        var r = URLRequest(url: url)
        r.httpMethod = method; r.httpBody = body
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("FamilAI", forHTTPHeaderField: "X-Requested-With")
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    private func checked(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Failure.message("Nessuna risposta da FamilOS") }
        guard (200..<300).contains(response.statusCode) else {
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw Failure.message(payload?["detail"] as? String ?? "FamilOS non disponibile (\(response.statusCode))")
        }
        return data
    }

    func pair(_ text: String) async {
        guard !pairing else { return }
        pairing = true; error = ""
        defer { pairing = false }
        do {
            guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  parts.scheme == "familos-cover", parts.host == "pair",
                  let host = parts.queryItems?.first(where: { $0.name == "server" })?.value,
                  let code = parts.queryItems?.first(where: { $0.name == "code" })?.value,
                  let base = URLComponents(string: host), base.scheme == "https", base.host != nil,
                  base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
                  base.path.isEmpty || base.path == "/" else { throw Failure.message("Inquadra il QR di Cover Studio nel tuo FamilOS") }
            let address = host.hasSuffix("/") ? String(host.dropLast()) : host
            guard let url = URL(string: address + "/api/cover/v1/devices/enroll") else { throw Failure.message("Indirizzo FamilOS non valido") }
            var r = URLRequest(url: url); r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("FamilAI", forHTTPHeaderField: "X-Requested-With")
            r.httpBody = try JSONSerialization.data(withJSONObject: ["pairing_code": code, "device_name": UIDevice.current.name])
            struct Enrollment: Decodable { let access_token: String; let owner_name: String }
            let value = try JSONDecoder().decode(Enrollment.self, from: await checked(r))
            try CoverKeychain.save(JSONEncoder().encode(CoverCredentials(server: address, token: value.access_token, owner: value.owner_name)))
            poller?.cancel(); activeJob = nil; UserDefaults.standard.removeObject(forKey: "cover.activeJob")
            server = address; token = value.access_token; owner = value.owner_name; gallery = []
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func disconnect() {
        poller?.cancel(); poller = nil; activeJob = nil
        CoverKeychain.remove(); UserDefaults.standard.removeObject(forKey: "cover.activeJob")
        token = ""; server = ""; owner = ""; gallery = []; generating = false; generatedImageID = nil
        generationStatus = ""; error = ""
    }

    func refresh() async {
        guard paired, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let data = try await checked(request("/images"))
            gallery = try JSONDecoder().decode([CoverArtwork].self, from: data)
            if activeJob != nil && poller == nil { track() }
        } catch { self.error = error.localizedDescription }
    }

    func image(_ id: String, thumbnail: Bool = false) async throws -> Data {
        let allowed = CharacterSet(charactersIn: "0123456789abcdef")
        guard id.count == 32, id.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { throw Failure.message("Immagine non valida") }
        return try await checked(request("/images/\(id)/content" + (thumbnail ? "?thumbnail=true" : "")))
    }

    func generate(prompt: String, style: String, provider: String = "auto", reference: Data? = nil) async {
        guard !generating else { return }
        generating = true; error = ""; generationStatus = "L’AI sta creando la tua immagine…"
        do {
            var payload: [String: Any] = ["request_id": UUID().uuidString, "prompt": prompt, "style": style, "provider": provider]
            if let reference {
                generationStatus = "Preparazione della tua foto per FLUX locale…"
                payload["reference_file_id"] = try await uploadReference(reference)
                generationStatus = "FLUX sta modificando la tua immagine…"
            }
            let body = try JSONSerialization.data(withJSONObject: payload)
            let data = try await checked(request("/generate", method: "POST", body: body))
            let job = try JSONDecoder().decode(CoverJob.self, from: data)
            activeJob = job.id; UserDefaults.standard.set(job.id, forKey: "cover.activeJob")
            track()
        } catch { generating = false; self.error = error.localizedDescription }
    }

    nonisolated static func reducedReference(_ original: Data) async throws -> Data {
        return try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(original as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary),
                  let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.9) else { throw Failure.message("Foto non leggibile") }
            return data
        }.value
    }

    private func uploadReference(_ original: Data) async throws -> String {
        let imageData = try await Self.reducedReference(original)
        let boundary = "CoverStudio-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"reference.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        body.append(imageData); body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var r = try request("/references", method: "POST", body: body)
        r.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        struct Reference: Decodable { let file_id: String }
        return try JSONDecoder().decode(Reference.self, from: await checked(r)).file_id
    }

    private func track() {
        guard let id = activeJob, poller == nil else { return }
        generating = true
        poller = Task { [weak self] in
            guard let self else { return }
            defer { self.poller = nil; self.generating = false }
            do {
                for _ in 0..<300 {
                    try Task.checkCancellation()
                    let job = try JSONDecoder().decode(CoverJob.self, from: await self.checked(self.request("/jobs/" + id)))
                    if job.status == "completed" || job.status == "failed" {
                        self.activeJob = nil; UserDefaults.standard.removeObject(forKey: "cover.activeJob")
                        if job.status == "failed" { throw Failure.message(job.error ?? "Generazione non riuscita") }
                        await self.refresh()
                        self.generatedImageID = job.image_id
                        self.generationStatus = "Immagine pronta. Puoi inviarla alla cover."
                        return
                    }
                    try await Task.sleep(for: .milliseconds(2500))
                }
                self.generationStatus = "La creazione continua su FamilOS. Aggiorna la galleria fra poco."
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
