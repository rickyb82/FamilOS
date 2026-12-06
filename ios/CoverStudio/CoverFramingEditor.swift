import SwiftUI

struct CoverFramingEditor: View {
    let image: UIImage
    let onConfirm: (CoverFraming) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var framing: CoverFraming
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var turn: Angle = .zero
    @GestureState private var drag: CGSize = .zero

    init(image: UIImage, initial: CoverFraming, onConfirm: @escaping (CoverFraming) -> Void) {
        self.image = image
        self.onConfirm = onConfirm
        _framing = State(initialValue: initial.constrained(image: image.size))
    }

    private func visible(diameter: CGFloat) -> CoverFraming {
        var value = framing
        value.zoom *= pinch
        value.rotation += turn.degrees
        value.offsetX += drag.width / diameter
        value.offsetY += drag.height / diameter
        return value.constrained(image: image.size)
    }

    private func update(_ change: (inout CoverFraming) -> Void) {
        var value = framing
        change(&value)
        framing = value.constrained(image: image.size)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Text("Scegli tu cosa entra nel cerchio.")
                        .font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    GeometryReader { geometry in
                        let diameter = min(geometry.size.width, geometry.size.height)
                        let crop = visible(diameter: diameter)
                        let size = crop.drawnSize(image: image.size, diameter: diameter)
                        ZStack {
                            Image(uiImage: image).resizable()
                                .frame(width: size.width, height: size.height)
                                .rotationEffect(.degrees(crop.rotation))
                                .offset(x: crop.offsetX * diameter, y: crop.offsetY * diameter)
                        }
                        .frame(width: diameter, height: diameter)
                        .clipShape(Circle())
                        .overlay {
                            // Guide lines are UI only; they never enter the transmitted bitmap.
                            Path { path in
                                for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
                                    path.move(to: CGPoint(x: diameter * fraction, y: 0))
                                    path.addLine(to: CGPoint(x: diameter * fraction, y: diameter))
                                    path.move(to: CGPoint(x: 0, y: diameter * fraction))
                                    path.addLine(to: CGPoint(x: diameter, y: diameter * fraction))
                                }
                            }.stroke(.white.opacity(0.35), lineWidth: 0.6).clipShape(Circle()).allowsHitTesting(false)
                        }
                        .contentShape(Circle())
                        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in update { $0.offsetX += value.translation.width / diameter; $0.offsetY += value.translation.height / diameter } })
                        .simultaneousGesture(MagnificationGesture().updating($pinch) { value, state, _ in state = value }
                            .onEnded { value in update { $0.zoom *= value } })
                        .simultaneousGesture(RotationGesture().updating($turn) { value, state, _ in state = value }
                            .onEnded { value in update { $0.rotation += value.degrees } })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Inquadratura della cover. Trascina, pizzica per lo zoom e ruota con due dita.")
                    }.frame(height: 330)
                    Text("Trascina per spostare. Usa due dita per ingrandire o ruotare.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    VStack(spacing: 18) {
                        VStack {
                            HStack { Text("Zoom"); Spacer(); Text(String(format: "%.1f×", framing.zoom)).monospacedDigit() }
                            Slider(value: Binding(get: { framing.zoom }, set: { value in update { $0.zoom = value } }), in: 1...8)
                                .accessibilityLabel("Zoom dell’immagine")
                        }
                        VStack {
                            HStack { Text("Rotazione"); Spacer(); Text(String(format: "%.0f°", framing.rotation)).monospacedDigit() }
                            Slider(value: Binding(get: { framing.rotation }, set: { value in update { $0.rotation = value } }), in: -180...180)
                                .accessibilityLabel("Rotazione dell’immagine")
                        }
                        HStack(spacing: 12) {
                            Button { update { $0.rotation -= 90 } } label: { Label("−90°", systemImage: "rotate.left") }
                            Button { update { $0.rotation += 90 } } label: { Label("+90°", systemImage: "rotate.right") }
                            Spacer()
                            Button("Centra") { update { $0.offsetX = 0; $0.offsetY = 0 } }
                        }.buttonStyle(.bordered)
                        Button("Reimposta zoom, posizione e angolo") { framing = CoverFraming() }
                            .font(.subheadline)
                    }
                    Button { onConfirm(framing); dismiss() } label: {
                        Text("Usa questa inquadratura").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    }.buttonStyle(.borderedProminent)
                }.padding(24)
            }
            .navigationTitle("Inquadra immagine").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
    }
}
