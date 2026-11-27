import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

private let ink = Color(red: 0.15, green: 0.17, blue: 0.14)
private let paper = Color(red: 0.97, green: 0.96, blue: 0.93)
private let accent = Color(red: 0.92, green: 0.40, blue: 0.22)

struct CoverStudioView: View {
    @ObservedObject var probe: CoverProbe
    @ObservedObject var transfer: RecordedCoverTransfer
    @ObservedObject var cloud: CoverCloud
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0
    @State private var showFiles = false
    @State private var showScanner = false
    @State private var showGenerator = false
    @State private var photo: PhotosPickerItem?
    @State private var pairText = ""
    @State private var loadingArtwork = false
    @State private var title = "La tua prossima cover."
    @State private var imageProvider = ""
    @FocusState private var pairingFocused: Bool
    private var editingDisabled: Bool { transfer.busy || transfer.preparing || loadingArtwork || !transfer.codecReady }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { studio }.tabItem { Label("Studio", systemImage: "circle.lefthalf.filled") }.tag(0)
            NavigationStack { library }.tabItem { Label("Galleria", systemImage: "square.grid.2x2") }.tag(1)
            NavigationStack { settings }.tabItem { Label("Impostazioni", systemImage: "slider.horizontal.3") }.tag(2)
        }
        .tint(accent).preferredColorScheme(.light)
        .sheet(isPresented: $showScanner) {
            QRScanner { text in showScanner = false; Task { await cloud.pair(text) } }.ignoresSafeArea()
        }
        .sheet(isPresented: $transfer.showFraming) {
            if let image = transfer.framingImage {
                CoverFramingEditor(image: image, initial: transfer.framing, onConfirm: transfer.applyFraming)
            }
        }
        .sheet(isPresented: $showGenerator) {
            CoverGenerator(cloud: cloud, onPair: { showGenerator = false; tab = 2 })
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { title = url.deletingPathExtension().lastPathComponent; transfer.prepareImageData(data, margin: 0); tab = 0 }
        }
        .onChange(of: photo) { _, item in
            Task {
                if let data = try? await item?.loadTransferable(type: Data.self) {
                    title = "La tua fotografia"; transfer.prepareImageData(data, margin: 0); tab = 0
                }
            }
        }
        .onChange(of: scenePhase) { _, value in if value == .active { Task { await cloud.refresh() } } }
        .onChange(of: cloud.generatedImageID) { _, id in
            if let item = cloud.gallery.first(where: { $0.id == id }) { showGenerator = false; Task { await select(item) } }
        }
        .alert("Cover Studio", isPresented: Binding(get: { !cloud.error.isEmpty }, set: { if !$0 { cloud.error = "" } })) {
            Button("OK") { cloud.error = "" }
        } message: { Text(cloud.error) }
        .task { await cloud.refresh() }
    }

    private var studio: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        eyebrow("FAMILOS · E-INK")
                        HStack(alignment: .top, spacing: 3) { Text("Cover Studio").font(.system(size: 34, weight: .bold, design: .rounded)).tracking(-1.5); Circle().fill(accent).frame(width: 8, height: 8).padding(.top, 8) }
                    }
                    Spacer()
                    Button { tab = 2 } label: { Image(systemName: cloud.paired ? "person.crop.circle.badge.checkmark" : "link.circle").font(.system(size: 30, weight: .light)).foregroundStyle(ink) }.accessibilityLabel("Collegamento FamilOS")
                }
                VStack(spacing: 21) {
                    eyebrow("LA TUA PROSSIMA COVER")
                    ZStack {
                        Circle().stroke(ink.opacity(0.12), lineWidth: 1).padding(1)
                        if let image = transfer.preview {
                            Image(uiImage: image).resizable().scaledToFit().clipShape(Circle())
                        } else {
                            VStack(spacing: 12) {
                                Image(systemName: "sparkles").font(.system(size: 66, weight: .light)).foregroundStyle(accent)
                                Text("Una nuova idea.\nUn nuovo lato di te.").font(.system(size: 21, weight: .semibold, design: .rounded)).multilineTextAlignment(.center)
                            }.padding(45)
                        }
                        if transfer.preparing || loadingArtwork { ProgressView().padding(20).background(.regularMaterial, in: Circle()) }
                    }.frame(maxWidth: 310).aspectRatio(1, contentMode: .fit)
                    Text(title).font(.system(size: 17, weight: .semibold, design: .rounded)).lineLimit(2).multilineTextAlignment(.center)
                    if transfer.hasCustomImage { Text(imageProvider.isEmpty ? "SN3G-31-V200 · anteprima circolare" : imageProvider).font(.caption).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity).padding(.vertical, 24).padding(.horizontal, 20)
                    .background(Color(red: 0.90, green: 0.92, blue: 0.87), in: RoundedRectangle(cornerRadius: 30))

                if transfer.hasCustomImage {
                    Button(action: transfer.start) { Label(transfer.busy ? "Aggiornamento in corso…" : "Invia alla cover", systemImage: "wave.3.right").frame(maxWidth: .infinity).padding(.vertical, 17) }
                        .buttonStyle(.plain).font(.headline).foregroundStyle(.white).background(ink, in: RoundedRectangle(cornerRadius: 17)).disabled(editingDisabled || probe.busy)
                    if transfer.busy || transfer.completed {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(transfer.completed ? "La tua cover è aggiornata." : "Tieni l’iPhone fermo sulla cover.", systemImage: transfer.completed ? "checkmark.circle.fill" : "iphone.radiowaves.left.and.right").font(.subheadline.bold())
                            if transfer.busy { ProgressView(value: transfer.progress).tint(accent); Text(transfer.status).font(.caption).foregroundStyle(.secondary); Button("Interrompi invio", role: .cancel, action: transfer.cancel).font(.caption) }
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(.white, in: RoundedRectangle(cornerRadius: 18))
                    } else { Text(transfer.status).font(.caption).foregroundStyle(.secondary) }
                    Button { transfer.showFraming = true } label: {
                        Label("Inquadra · zoom, posizione e rotazione", systemImage: "crop.rotate")
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                    }.buttonStyle(.bordered).disabled(editingDisabled)
                    DisclosureGroup("Anteprima e-ink · 4 colori") {
                        if let encoded = transfer.encodedPreview {
                            Image(uiImage: encoded).resizable().interpolation(.none).scaledToFit().clipShape(Circle())
                                .frame(maxWidth: 290).frame(maxWidth: .infinity).padding(.top, 12)
                        }
                        Text("Bianco, nero, rosso e giallo. Le sfumature sono ricostruite con una trama di punti.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.font(.subheadline)

                }
                Button { showGenerator = true } label: {
                    HStack(spacing: 15) { Image(systemName: "sparkles").font(.title2); VStack(alignment: .leading, spacing: 5) { Text("Crea con FamilOS").font(.headline); Text("La tua immaginazione, sulla cover.").font(.caption) }; Spacer(); Image(systemName: "arrow.up.right") }.padding(21).foregroundStyle(ink).background(accent.opacity(0.17), in: RoundedRectangle(cornerRadius: 23))
                }.disabled(transfer.busy)
                HStack(spacing: 12) {
                    PhotosPicker(selection: $photo, matching: .images) { Label("Da Foto", systemImage: "photo").frame(maxWidth: .infinity).padding(.vertical, 17).background(.white, in: RoundedRectangle(cornerRadius: 17)) }
                    Button { showFiles = true } label: { Label("Da File", systemImage: "folder").frame(maxWidth: .infinity).padding(.vertical, 17).background(.white, in: RoundedRectangle(cornerRadius: 17)) }
                }.font(.subheadline.weight(.medium)).foregroundStyle(ink).disabled(editingDisabled)
                Text("L’immagine scelta si invia anche senza Internet.").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }.padding(23)
        }.background(paper).foregroundStyle(ink).toolbar(.hidden, for: .navigationBar)
    }

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                eyebrow("LE TUE CREAZIONI")
                Text("Una galleria\ntutta tua.").font(.system(size: 36, weight: .bold, design: .rounded)).tracking(-1.5)
                if !cloud.paired {
                    Text("Collega FamilOS per ritrovare qui le immagini create sul server o sull’iPhone.").foregroundStyle(.secondary)
                    Button("Collega FamilOS") { tab = 2 }.buttonStyle(.borderedProminent)
                } else if cloud.gallery.isEmpty {
                    ContentUnavailableView("La prima idea parte da qui", systemImage: "sparkles", description: Text("Descrivi un’immagine e creala con l’AI di FamilOS."))
                    Button("Crea la prima immagine") { showGenerator = true }.buttonStyle(.borderedProminent)
                }
                if cloud.generating { HStack { ProgressView(); Text("L’AI sta creando la tua immagine…").font(.subheadline) } }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                    ForEach(cloud.gallery) { item in
                        Button { Task { await select(item) } } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                CloudArtworkImage(cloud: cloud, item: item).aspectRatio(1, contentMode: .fit).clipShape(Circle())
                                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2).foregroundStyle(ink)
                                Text(Date(timeIntervalSince1970: item.created), style: .date).font(.caption2).foregroundStyle(.secondary)
                            }.padding(14).background(.white, in: RoundedRectangle(cornerRadius: 22))
                        }.buttonStyle(.plain).disabled(editingDisabled)
                    }
                }
                Button { transfer.useGeneratedTest(margin: 0); title = "La volpe astronauta"; tab = 0 } label: { Label("La volpe astronauta · immagine di prova", systemImage: "star.circle").font(.subheadline) }.disabled(editingDisabled)
            }.padding(23)
        }.background(paper).foregroundStyle(ink).navigationTitle("Galleria").navigationBarTitleDisplayMode(.inline)
            .refreshable { await cloud.refresh() }
            .toolbar { Button { Task { await cloud.refresh() } } label: { Image(systemName: "arrow.clockwise") }.disabled(cloud.loading) }
    }

    private var settings: some View {
        List {
            Section {
                HStack(spacing: 14) { Image(systemName: "circle.lefthalf.filled").font(.system(size: 35)).foregroundStyle(accent); VStack(alignment: .leading, spacing: 4) { Text("Cover Studio").font(.headline); Text("La tua cover, ogni giorno diversa.").font(.caption).foregroundStyle(.secondary) } }.padding(.vertical, 10)
            }
            Section("Il tuo FamilOS") {
                if cloud.paired {
                    Label(cloud.owner, systemImage: "checkmark.seal.fill")
                    Text(cloud.server).font(.caption).foregroundStyle(.secondary)
                    Button("Aggiorna galleria") { Task { await cloud.refresh() } }
                    Button("Scollega questo iPhone", role: .destructive) { cloud.disconnect() }
                } else {
                    Text("Sul computer apri FamilOS → Cover Studio → iPhone → Crea QR di associazione.").font(.subheadline)
                    Button { showScanner = true } label: { Label("Scansiona QR FamilOS", systemImage: "qrcode.viewfinder") }.disabled(cloud.pairing)
                    DisclosureGroup("Incolla un collegamento di associazione") {
                        TextField("familos-cover://pair?…", text: $pairText, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled().focused($pairingFocused)
                        Button("Associa") { pairingFocused = false; Task { await cloud.pair(pairText) } }.disabled(pairText.isEmpty || cloud.pairing)
                    }
                }
                if cloud.pairing { ProgressView("Associazione…") }
            }
            Section("La tua cover") {
                LabeledContent("Modello", value: "SN3G-31-V200")
                LabeledContent("Collegamento", value: "NFC")
                Text("Per inviare un’immagine, avvicina la parte superiore dell’iPhone alla cover e mantienila ferma fino alla conferma.").font(.caption).foregroundStyle(.secondary)
                Button("Carica la volpe di prova") { transfer.useGeneratedTest(margin: 0); title = "La volpe astronauta"; tab = 0 }.disabled(editingDisabled)
            }
            Section {
                DisclosureGroup("Diagnosi NFC") {
                    Button("Leggi identità cover", action: probe.start).disabled(probe.busy || transfer.busy)
                    Text(probe.status).font(.caption)
                    if probe.busy { Button("Interrompi lettura", action: probe.cancel) }
                    if !transfer.responses.isEmpty { ForEach(Array(transfer.responses.enumerated()), id: \.offset) { _, value in Text(value).font(.caption.monospaced()) } }
                }
                LabeledContent("Versione", value: "2.0")
            }
        }.scrollContentBackground(.hidden).background(paper).navigationTitle("Impostazioni")
            .scrollDismissesKeyboard(.interactively)
            .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Fine") { pairingFocused = false } } }
    }

    private func eyebrow(_ text: String) -> some View { Text(text).font(.system(size: 10, weight: .bold)).tracking(2).foregroundStyle(ink.opacity(0.5)) }

    private func select(_ item: CoverArtwork) async {
        guard !editingDisabled else { return }
        loadingArtwork = true; tab = 0
        defer { loadingArtwork = false }
        do {
            let data = try await cloud.image(item.id)
            title = item.title
            imageProvider = item.provider == "comfyui" ? "Creata con FLUX locale" : item.provider == "openai" ? (item.fallback_reason == nil ? "Creata con OpenAI" : "Creata con OpenAI · FLUX non disponibile") : ""
            transfer.prepareImageData(data, margin: 0, alreadyCircular: true)
        } catch { cloud.error = error.localizedDescription }
    }
}

private struct CloudArtworkImage: View {
    @ObservedObject var cloud: CoverCloud
    let item: CoverArtwork
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Image(systemName: "photo").foregroundStyle(.secondary) }
            else { ProgressView() }
        }.task(id: item.id) {
            do { image = UIImage(data: try await cloud.image(item.id, thumbnail: true)) } catch { failed = true }
        }
    }
}

private struct CoverGenerator: View {
    @ObservedObject var cloud: CoverCloud
    var onPair: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var style = "illustration"
    @State private var provider = "auto"
    @State private var referencePhoto: PhotosPickerItem?
    @State private var referenceData: Data?
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    Text("Cosa vuoi portare\nsulla tua cover?").font(.system(size: 36, weight: .bold, design: .rounded)).tracking(-1.5).onTapGesture { focused = false }
                    Text(referenceData == nil ? "Descrivi un’idea oppure aggiungi una tua foto da modificare." : "Scrivi cosa cambiare e la resa che desideri: fotografica, illustrata, cinematografica…").foregroundStyle(.secondary).onTapGesture { focused = false }
                    PhotosPicker(selection: $referencePhoto, matching: .images) { Label(referenceData == nil ? "Aggiungi una tua foto da modificare" : "Scegli un’altra foto", systemImage: "photo.badge.plus").font(.subheadline) }.disabled(cloud.generating)
                    if let data = referenceData, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 170).clipShape(RoundedRectangle(cornerRadius: 15)).frame(maxWidth: .infinity)
                        Button("Rimuovi foto", role: .destructive) { referenceData = nil; referencePhoto = nil }.font(.caption).disabled(cloud.generating)
                    }
                    TextField("Un astronauta che pesca stelle…", text: $prompt, axis: .vertical).lineLimit(5...9).padding(18).background(.white, in: RoundedRectangle(cornerRadius: 18)).focused($focused).onChange(of: prompt) { _, value in if value.count > 2000 { prompt = String(value.prefix(2000)) } }
                    Picker("Stile", selection: $style) { Text("Illustrazione").tag("illustration"); Text("Foto").tag("photo"); Text("Minimal").tag("minimal") }.pickerStyle(.segmented)
                    Picker("Generatore", selection: $provider) { Text("Predefinito FamilOS").tag("auto"); Text("FLUX locale").tag("comfyui"); Text("OpenAI").tag("openai") }
                    if !cloud.paired { Button("Collega FamilOS per creare immagini", action: onPair).buttonStyle(.borderedProminent) }
                    else {
                        Button { focused = false; Task { await cloud.generate(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), style: style, provider: provider, reference: referenceData) } } label: { Label(cloud.generating ? "Creazione in corso…" : referenceData == nil ? "Genera con FamilOS" : "Modifica con FamilOS", systemImage: "sparkles").frame(maxWidth: .infinity).padding(.vertical, 16) }.buttonStyle(.plain).font(.headline).foregroundStyle(.white).background(ink, in: RoundedRectangle(cornerRadius: 17)).disabled(cloud.generating || prompt.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                    }
                    if cloud.generating { ProgressView(); Text(cloud.generationStatus).font(.subheadline) }
                    Text("FLUX ha la priorità. OpenAI viene usato solo se lo scegli oppure se FLUX non è disponibile. Il risultato indica il motore utilizzato.").font(.caption).foregroundStyle(.secondary).onTapGesture { focused = false }
                }.padding(25)
            }.background(paper).foregroundStyle(ink).scrollDismissesKeyboard(.interactively)
                .onChange(of: referencePhoto) { _, item in Task { if let data = try? await item?.loadTransferable(type: Data.self) { referenceData = try? await CoverCloud.reducedReference(data); style = "photo" } } }
                .navigationTitle("Crea con l’AI").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Chiudi") { dismiss() } }; ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Fine") { focused = false } } }
        }.tint(accent).preferredColorScheme(.light)
    }
}
