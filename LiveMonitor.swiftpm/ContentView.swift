import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var capture = CaptureManager()
    @StateObject private var library = LUTLibrary()

    @AppStorage("selectedLUT") private var selectedLUT = ""
    @AppStorage("lutEnabled") private var lutEnabled = true
    @AppStorage("lutIntensity") private var intensity = 1.0
    @AppStorage("falseColor") private var falseColor = false
    @AppStorage("zebras") private var zebras = false
    @AppStorage("zebraLevel") private var zebraLevel = 95
    @AppStorage("peaking") private var peaking = false
    @AppStorage("peakingSensitivity") private var peakingSensitivity = 1 // 0 low, 1 medium, 2 high
    @AppStorage("frameGuide") private var frameGuide = FrameGuide.none
    @AppStorage("guideMask") private var guideMask = 0.6
    @AppStorage("thirds") private var thirds = false
    @AppStorage("safeAreas") private var safeAreas = false
    @AppStorage("centerMark") private var centerMark = false

    @State private var showControls = true
    @State private var showImporter = false
    @State private var showManager = false
    @State private var alertMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PreviewView(renderer: capture.renderer)
                .ignoresSafeArea()

            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                }

            if capture.status == .running, let format = capture.activeFormat {
                GuidesOverlay(
                    videoSize: CGSize(width: CGFloat(format.width), height: CGFloat(format.height)),
                    frameGuide: frameGuide,
                    maskOpacity: guideMask,
                    thirds: thirds,
                    safeAreas: safeAreas,
                    centerMark: centerMark
                )
                .ignoresSafeArea()
            }

            statusOverlay

            if falseColor && capture.status == .running {
                VStack {
                    Spacer()
                    FalseColorLegend()
                        .padding(.bottom, showControls ? 84 : 20)
                }
                .allowsHitTesting(false)
            }

            if showControls {
                controls.transition(.opacity)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            capture.renderer.setIntensity(intensity)
            capture.renderer.setLUTEnabled(lutEnabled)
            updateExposureTools()
            loadSelectedLUT()
            capture.start()
        }
        .onChange(of: selectedLUT) { loadSelectedLUT() }
        .onChange(of: intensity) { capture.renderer.setIntensity(intensity) }
        .onChange(of: lutEnabled) { capture.renderer.setLUTEnabled(lutEnabled) }
        .onChange(of: falseColor) { updateExposureTools() }
        .onChange(of: zebras) { updateExposureTools() }
        .onChange(of: zebraLevel) { updateExposureTools() }
        .onChange(of: peaking) { updateExposureTools() }
        .onChange(of: peakingSensitivity) { updateExposureTools() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            handleImport(result)
        }
        .sheet(isPresented: $showManager) {
            LUTManagerView(library: library, selected: $selectedLUT)
        }
        .alert("LUT problem", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - Overlays

    @ViewBuilder
    private var statusOverlay: some View {
        switch capture.status {
        case .starting:
            ProgressView().tint(.white)
        case .permissionDenied:
            message(
                title: "Camera access is off",
                detail: "The capture card counts as a camera. Allow access in Settings to see the picture.",
                action: ("Open Settings", {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                })
            )
        case .waitingForDevice:
            message(
                title: "No capture card detected",
                detail: "Plug the HDMI capture card into the iPad's USB-C port. The picture appears as soon as it's connected.",
                action: nil
            )
        case .failed(let error):
            message(title: "The capture card didn't start", detail: error, action: nil)
        case .running:
            EmptyView()
        }
    }

    private func message(title: String, detail: String, action: (String, () -> Void)?) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "cable.connector.horizontal")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var controls: some View {
        VStack {
            HStack(alignment: .top) {
                if capture.status == .running { statusPill }
                Spacer()
                exposureButtons
                settingsMenu
            }
            Spacer()
            HStack(spacing: 14) {
                lutMenu

                Button {
                    lutEnabled.toggle()
                } label: {
                    Label(lutEnabled ? "LUT on" : "LUT off",
                          systemImage: lutEnabled ? "circle.lefthalf.filled" : "circle.dashed")
                        .frame(minWidth: 84)
                }
                .buttonStyle(.bordered)
                .tint(lutEnabled ? .orange : .gray)
                .disabled(selectedLUT.isEmpty)

                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                    Slider(value: $intensity, in: 0...1)
                        .frame(width: 180)
                    Text("\(Int((intensity * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                .disabled(selectedLUT.isEmpty || !lutEnabled)
                .opacity(selectedLUT.isEmpty || !lutEnabled ? 0.4 : 1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .padding(20)
    }

    private var exposureButtons: some View {
        HStack(spacing: 10) {
            Button {
                falseColor.toggle()
            } label: {
                Label("False color", systemImage: "paintpalette")
            }
            .buttonStyle(.bordered)
            .tint(falseColor ? .orange : .gray)

            Menu {
                Toggle("Show zebras", isOn: $zebras)
                Picker("Level", selection: $zebraLevel) {
                    ForEach([70, 80, 90, 95, 100], id: \.self) { Text("\($0)%").tag($0) }
                }
            } label: {
                Label(zebras ? "Zebras \(zebraLevel)%" : "Zebras", systemImage: "line.diagonal")
            } primaryAction: {
                zebras.toggle()
            }
            .buttonStyle(.bordered)
            .tint(zebras ? .orange : .gray)

            Menu {
                Toggle("Show focus peaking", isOn: $peaking)
                Picker("Sensitivity", selection: $peakingSensitivity) {
                    Text("Low").tag(0)
                    Text("Medium").tag(1)
                    Text("High").tag(2)
                }
            } label: {
                Label("Peaking", systemImage: "scope")
            } primaryAction: {
                peaking.toggle()
            }
            .buttonStyle(.bordered)
            .tint(peaking ? .orange : .gray)

            Menu {
                Picker("Frame guide", selection: $frameGuide) {
                    ForEach(FrameGuide.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("Outside the frame", selection: $guideMask) {
                    Text("Line only").tag(0.0)
                    Text("Dim").tag(0.6)
                    Text("Black").tag(1.0)
                }
                .pickerStyle(.menu)
                Divider()
                Toggle("Rule of thirds", isOn: $thirds)
                Toggle("Safe areas (93% / 90%)", isOn: $safeAreas)
                Toggle("Centre mark", isOn: $centerMark)
            } label: {
                Label("Guides", systemImage: "squareshape.split.3x3")
            }
            .buttonStyle(.bordered)
            .tint(guidesActive ? .orange : .gray)
        }
        .padding(.trailing, 4)
    }

    private func updateExposureTools() {
        capture.renderer.setExposureTools(
            falseColor: falseColor,
            zebra: zebras,
            zebraThreshold: Double(zebraLevel) / 100,
            peaking: peaking,
            peakingThreshold: [0.6, 0.4, 0.25][min(max(peakingSensitivity, 0), 2)]
        )
    }

    private var guidesActive: Bool {
        frameGuide != .none || thirds || safeAreas || centerMark
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle().fill(.green).frame(width: 8, height: 8)
            Text(statusText)
                .font(.footnote.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var statusText: String {
        var parts = [capture.deviceName]
        if let format = capture.activeFormat { parts.append("\(format.width)×\(format.height)") }
        if capture.measuredFPS > 0 { parts.append(String(format: "%.1f fps", capture.measuredFPS)) }
        return parts.joined(separator: " · ")
    }

    private var lutMenu: some View {
        Menu {
            Picker("LUT", selection: $selectedLUT) {
                Text("None").tag("")
                ForEach(library.names, id: \.self) { name in
                    Text(LUTLibrary.displayName(name)).tag(name)
                }
            }
            Divider()
            Button("Import .cube files…", systemImage: "square.and.arrow.down") { showImporter = true }
            Button("Manage LUTs…", systemImage: "list.bullet") { showManager = true }
                .disabled(library.names.isEmpty)
        } label: {
            Label(selectedLUT.isEmpty ? "No LUT" : LUTLibrary.displayName(selectedLUT),
                  systemImage: "camera.filters")
                .lineLimit(1)
                .frame(maxWidth: 220)
        }
        .buttonStyle(.bordered)
    }

    private var settingsMenu: some View {
        Menu {
            if capture.devices.count > 1 {
                Picker("Input", selection: Binding(
                    get: { capture.currentDeviceID ?? "" },
                    set: { capture.selectDevice(id: $0) }
                )) {
                    ForEach(capture.devices) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
            }
            if !capture.formats.isEmpty {
                Picker("Video format", selection: Binding(
                    get: { capture.activeFormat?.id ?? -1 },
                    set: { id in
                        if let option = capture.formats.first(where: { $0.id == id }) {
                            capture.selectFormat(option)
                        }
                    }
                )) {
                    ForEach(capture.formats) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.menu)
            } else {
                Text("Connect a capture card to choose a format")
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.title3)
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
        }
    }

    // MARK: - LUT handling

    private func loadSelectedLUT() {
        let name = selectedLUT
        guard !name.isEmpty else {
            capture.renderer.setLUT(nil)
            return
        }
        let url = library.fileURL(for: name)
        let renderer = capture.renderer
        Task.detached(priority: .userInitiated) {
            do {
                let lut = try CubeLUT.load(from: url)
                await MainActor.run {
                    // Ignore a slow load that finished after the user picked something else.
                    if selectedLUT == name { renderer.setLUT(lut) }
                }
            } catch {
                await MainActor.run {
                    if selectedLUT == name {
                        alertMessage = "\(LUTLibrary.displayName(name)): \(error.localizedDescription)"
                        selectedLUT = ""
                    }
                }
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            let outcome = library.importFiles(urls)
            if let first = outcome.imported.first { selectedLUT = first }
            if !outcome.failures.isEmpty {
                alertMessage = "These files couldn't be imported:\n" + outcome.failures.joined(separator: "\n")
            }
        case .failure(let error):
            alertMessage = error.localizedDescription
        }
    }
}

struct LUTManagerView: View {
    @ObservedObject var library: LUTLibrary
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(library.names, id: \.self) { name in
                    HStack {
                        Text(LUTLibrary.displayName(name))
                        Spacer()
                        if name == selected {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
                .onDelete { offsets in
                    let doomed = offsets.map { library.names[$0] }
                    for name in doomed {
                        if name == selected { selected = "" }
                        library.delete(name)
                    }
                }
            }
            .overlay {
                if library.names.isEmpty {
                    ContentUnavailableView("No LUTs", systemImage: "camera.filters")
                }
            }
            .navigationTitle("LUTs")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Key for the false-colour scale, built from the same bands the shader uses.
struct FalseColorLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(ExposureOverlay.bands.enumerated()), id: \.offset) { _, band in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(red: Double(band.color.x), green: Double(band.color.y), blue: Double(band.color.z)))
                        .frame(width: 14, height: 14)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(band.label).font(.caption2.weight(.semibold))
                        Text(range(band)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func range(_ band: (lower: Double, upper: Double, color: SIMD3<Float>, label: String)) -> String {
        func pct(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }
        if band.lower < 0 { return "< \(pct(band.upper))%" }
        if band.upper > 100 { return "≥ \(pct(band.lower))%" }
        return "\(pct(band.lower))–\(pct(band.upper))%"
    }
}
