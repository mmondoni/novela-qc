import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - Embedded PDF Viewer (PDFKit)

struct PDFKitRepresentedView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = NSColor.windowBackgroundColor
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}

// MARK: - ViewModel

@MainActor
final class QCViewModel: ObservableObject {
    @Published var selectedFiles: [URL] = []
    @Published var batchTitle: String = "Lote"
    @Published var scriptURL: URL? = nil
    @Published var scriptEpisodeCount: Int = 0
    @Published var exportAudio: Bool = true
    @Published var exportContactSheets: Bool = true

    // AI Settings (persisted in UserDefaults)
    @Published var geminiApiKey: String = UserDefaults.standard.string(forKey: "NovelaQC.geminiApiKey") ?? "" {
        didSet { UserDefaults.standard.set(geminiApiKey, forKey: "NovelaQC.geminiApiKey") }
    }
    @Published var geminiModel: String = UserDefaults.standard.string(forKey: "NovelaQC.geminiModel") ?? "gemini-2.5-flash" {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "NovelaQC.geminiModel") }
    }
    @Published var directorName: String = UserDefaults.standard.string(forKey: "NovelaQC.directorName") ?? "Fábio" {
        didSet { UserDefaults.standard.set(directorName, forKey: "NovelaQC.directorName") }
    }
    @Published var hideIntroOnLaunch: Bool = UserDefaults.standard.bool(forKey: "NovelaQC.hideIntro") {
        didSet { UserDefaults.standard.set(hideIntroOnLaunch, forKey: "NovelaQC.hideIntro") }
    }

    @Published var isRunning: Bool = false
    @Published var progress: Double = 0
    @Published var statusText: String = "Arraste uma pasta ou clique em Selecionar Pasta"
    @Published var logLines: [String] = []

    @Published var results: [EpisodeQCResult] = []
    @Published var outputFolder: URL? = nil
    @Published var pdfURL: URL? = nil
    @Published var txtURL: URL? = nil
    @Published var whatsappText: String = ""
    @Published var copiedToast: Bool = false
    @Published var isDropTargeted: Bool = false
    @Published var selectedTab: Int = 0 // 0 = QC, 1 = PDF, 2 = WhatsApp
    @Published var showIntro: Bool = !UserDefaults.standard.bool(forKey: "NovelaQC.hideIntro")
    @Published var showSettings: Bool = false
    @Published var showAbout: Bool = false

    private var scriptMap: [Int: String] = [:]
    private var cancelRequested = false

    var hasApiKey: Bool {
        !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Escolha a pasta contendo os episódios (.mp4)"
        panel.prompt = "Selecionar Pasta"
        if panel.runModal() == .OK, let url = panel.url {
            loadURLs([url])
        }
    }

    func selectVideos() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        panel.message = "Selecione um ou mais vídeos (.mp4 / .mov)"
        panel.prompt = "Selecionar Vídeos"
        if panel.runModal() == .OK {
            loadURLs(panel.urls)
        }
    }

    func selectScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pdf, .plainText]
        panel.message = "Selecione o roteiro oficial (.pdf ou .txt)"
        panel.prompt = "Anexar Roteiro"
        if panel.runModal() == .OK, let url = panel.url {
            loadScript(url: url)
        }
    }

    func loadScript(url: URL) {
        let map = ScriptParser.loadScriptByEpisode(url: url)
        scriptURL = url
        scriptMap = map
        scriptEpisodeCount = map.keys.filter { $0 > 0 }.count
    }

    func clearScript() {
        scriptURL = nil
        scriptMap = [:]
        scriptEpisodeCount = 0
    }

    func loadURLs(_ urls: [URL]) {
        var found: [URL] = []
        let fm = FileManager.default
        let exts = Set(["mp4", "mov", "m4v"])
        var resolvedTitle = "Lote"

        for url in urls {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                resolvedTitle = url.lastPathComponent
                if let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    for item in items where exts.contains(item.pathExtension.lowercased()) {
                        found.append(item)
                    }
                }
            } else if exts.contains(url.pathExtension.lowercased()) {
                found.append(url)
            } else if ["pdf", "txt"].contains(url.pathExtension.lowercased()) {
                loadScript(url: url)
            }
        }

        if found.isEmpty && scriptURL != nil {
            return
        }

        found.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if urls.count == 1, found.count == 1, resolvedTitle == "Lote" {
            resolvedTitle = (found[0].lastPathComponent as NSString).deletingPathExtension
        } else if let parent = found.first?.deletingLastPathComponent().lastPathComponent, resolvedTitle == "Lote" {
            resolvedTitle = parent
        }

        batchTitle = resolvedTitle
        selectedFiles = found
        results = []
        pdfURL = nil
        txtURL = nil
        whatsappText = ""
        logLines = []
        progress = 0
        selectedTab = 0
        statusText = found.isEmpty ? "Nenhum arquivo .mp4 encontrado" : "\(found.count) vídeo(s) pronto(s) para QC"
    }

    func cancel() {
        cancelRequested = true
        statusText = "Cancelando após o episódio atual..."
    }

    func startQC() {
        guard !selectedFiles.isEmpty, !isRunning else { return }
        isRunning = true
        cancelRequested = false
        results = []
        logLines = []
        progress = 0
        pdfURL = nil
        txtURL = nil
        whatsappText = ""
        selectedTab = 0

        let files = selectedFiles
        let title = batchTitle
        let opts = QCOptions(
            exportAudio: exportAudio,
            exportContactSheets: exportContactSheets,
            directorName: directorName,
            geminiApiKey: geminiApiKey,
            geminiModel: geminiModel,
            scriptByEpisode: scriptMap
        )

        let baseDir = files[0].deletingLastPathComponent()
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmm"
        let outRoot = baseDir.appendingPathComponent("QC_\(title)_\(df.string(from: Date()))")
        try? FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)
        outputFolder = outRoot

        let modeDesc = hasApiKey ? "Modo Completo (Vídeo + IA Áudio/Legenda)" : (scriptURL != nil ? "Modo Offline + Roteiro" : "Modo Offline (Vídeo + Ortografia básica)")
        statusText = "Iniciando \(modeDesc) em \(files.count) vídeo(s)..."
        logLines.append("▶ \(modeDesc)")

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let total = files.count
            var collected: [EpisodeQCResult] = []
            let lock = NSLock()
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))

            var doneCount = 0

            for fileURL in files {
                queue.addOperation {
                    let isCancelled = DispatchQueue.main.sync { self.cancelRequested }
                    if isCancelled { return }

                    let epName = (fileURL.lastPathComponent as NSString).deletingPathExtension
                    let epDir = outRoot.appendingPathComponent(epName)

                    do {
                        let res = try QCEngine.analyzeEpisode(url: fileURL, outputDir: epDir, options: opts)
                        lock.lock()
                        collected.append(res)
                        doneCount += 1
                        let curDone = doneCount
                        lock.unlock()

                        let totalLeg = res.subtitleTypos.count + res.aiSubtitleIssues.count
                        let aiCrit = res.aiAudioIssues.filter { $0.severity.uppercased().contains("CRÍTICO") || $0.severity.uppercased().contains("CRITICO") }.count
                        let flagStr: String
                        if res.hasCritical {
                            flagStr = "CRÍTICO (MP:\(res.mediaPending.count) BLK:\(res.blackFrames.count) FLSH:\(res.flashFrames.count) AUD:\(aiCrit) LEG:\(totalLeg))"
                        } else if res.hasAttention || res.hasSubTypos {
                            flagStr = "ATENÇÃO (SIL:\(res.silences.count) COR:\(res.colorSuspects.count) LEG:\(totalLeg))"
                        } else {
                            flagStr = "OK"
                        }
                        let notePart = res.aiNote.map { " [\($0)]" } ?? ""
                        let msg = String(format: "[%02d/%02d] %@ (%.1fs) — %@%@", curDone, total, res.fileName, res.elapsed, flagStr, notePart)
                        Task { @MainActor in
                            self.progress = Double(curDone) / Double(total)
                            self.statusText = "Analisando (\(curDone)/\(total)): \(res.fileName)"
                            self.logLines.append(msg)
                        }
                    } catch {
                        lock.lock()
                        doneCount += 1
                        let curDone = doneCount
                        lock.unlock()
                        let msg = "[\(curDone)/\(total)] ERRO \(fileURL.lastPathComponent): \(error.localizedDescription)"
                        Task { @MainActor in
                            self.progress = Double(curDone) / Double(total)
                            self.logLines.append(msg)
                        }
                    }
                }
            }

            queue.waitUntilAllOperationsAreFinished()

            let finalResults = collected.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
            let waText = ReportGenerator.generateWhatsAppText(results: finalResults, batchName: title)
            let txtFile = outRoot.appendingPathComponent("QC_WhatsApp.txt")
            try? waText.write(to: txtFile, atomically: true, encoding: .utf8)

            let pdfFile = outRoot.appendingPathComponent("QC_Relatorio.pdf")
            let pdfOK = ReportGenerator.generatePDF(results: finalResults, batchName: title, to: pdfFile)

            Task { @MainActor in
                self.results = finalResults
                self.whatsappText = waText
                self.txtURL = txtFile
                self.pdfURL = pdfOK ? pdfFile : nil
                self.isRunning = false
                self.progress = 1.0
                self.statusText = self.cancelRequested
                    ? "Cancelado (\(finalResults.count)/\(total) processados)"
                    : "Concluído! Veja o PDF ou copie o texto do WhatsApp nas abas acima."
            }
        }
    }

    func copyWhatsApp() {
        guard !whatsappText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(whatsappText, forType: .string)
        copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.copiedToast = false
        }
    }
}

// MARK: - App Logo View

struct AppLogoView: View {
    var body: some View {
        if let resURL = Bundle.main.url(forResource: "logo", withExtension: "png"),
           let nsImg = NSImage(contentsOf: resURL) {
            Image(nsImage: nsImg)
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .cornerRadius(10)
                .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(LinearGradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.30), Color(red: 0.08, green: 0.55, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 22))
                    .foregroundColor(.white)
            }
        }
    }
}

// MARK: - Codes Legend Bar

struct CodesLegendView: View {
    let items: [(String, String)] = [
        ("MP", "Media Pending/Offline"),
        ("BLK", "Black no export"),
        ("FLSH", "Frame piscando"),
        ("AUD", "Voz vazada/Áudio IA"),
        ("SIL", "Silêncio"),
        ("COR", "Cor/Log"),
        ("LEG", "Legenda")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("LEGENDA DOS CÓDIGOS")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                ForEach(items, id: \.0) { code, desc in
                    HStack(spacing: 3) {
                        Text(code)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.16))
                            .cornerRadius(4)
                        Text(desc)
                            .font(.system(size: 9.5))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(7)
    }
}

// MARK: - Main Content View

struct ContentView: View {
    @StateObject private var vm = QCViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top Header
            HStack(spacing: 12) {
                AppLogoView()
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Novela QC")
                            .font(.system(size: 20, weight: .bold))
                        Text("v1.1")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15))
                            .foregroundColor(.accentColor)
                            .cornerRadius(5)
                    }
                    Text("Revisão técnica frame-perfect • PDF + WhatsApp")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Button(action: { vm.selectFolder() }) {
                        Label("Pasta", systemImage: "folder.badge.plus")
                    }
                    .disabled(vm.isRunning)

                    Button(action: { vm.selectVideos() }) {
                        Label("Vídeos", systemImage: "film")
                    }
                    .disabled(vm.isRunning)

                    Button(action: { vm.showSettings = true }) {
                        Label(vm.hasApiKey ? "IA Ativa" : "Configurar IA", systemImage: vm.hasApiKey ? "sparkles" : "key.fill")
                    }
                    .tint(vm.hasApiKey ? .green : .orange)
                    .disabled(vm.isRunning)

                    Button(action: { vm.showIntro = true }) {
                        Image(systemName: "questionmark.circle")
                    }
                    .help("Guia de Uso")

                    Button(action: { vm.showAbout = true }) {
                        Image(systemName: "info.circle")
                    }
                    .help("Sobre o Novela QC")
                }
            }

            // Tab Switcher
            Picker("", selection: $vm.selectedTab) {
                Text("Executar QC").tag(0)
                Text(vm.pdfURL != nil ? "Relatório PDF ●" : "Relatório PDF").tag(1)
                Text(vm.whatsappText.isEmpty ? "Texto WhatsApp" : "Texto WhatsApp ●").tag(2)
            }
            .pickerStyle(.segmented)

            if vm.selectedTab == 0 {
                qcRunnerTab
            } else if vm.selectedTab == 1 {
                pdfViewerTab
            } else {
                whatsappTab
            }
        }
        .padding(16)
        .frame(minWidth: 780, minHeight: 600)
        .sheet(isPresented: $vm.showIntro) {
            IntroOnboardingView(
                hideOnLaunch: $vm.hideIntroOnLaunch,
                onOpenSettings: {
                    vm.showIntro = false
                    vm.showSettings = true
                },
                onClose: { vm.showIntro = false }
            )
        }
        .sheet(isPresented: $vm.showSettings) {
            AISettingsView(vm: vm, onClose: { vm.showSettings = false })
        }
        .sheet(isPresented: $vm.showAbout) {
            AboutView(onClose: { vm.showAbout = false })
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenAboutNovelaQC"))) { _ in
            vm.showAbout = true
        }
    }

    // MARK: Tab 0 - Runner

    private var qcRunnerTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Pro-tip banner when API key or Script is missing
            if !vm.hasApiKey || vm.scriptURL == nil {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.shield.fill")
                        .foregroundColor(.orange)
                    Text(
                        !vm.hasApiKey
                            ? "Dica: para revisão FODA (ouvir Voz do \(vm.directorName), efeitos com a boca e bater legenda × áudio), adicione o Roteiro + sua Gemini API Key."
                            : "IA ativa! Anexe o Roteiro (.pdf/.txt) abaixo para bater todas as legendas com o texto oficial."
                    )
                    .font(.system(size: 11))
                    Spacer()
                    if !vm.hasApiKey {
                        Button("Configurar IA") { vm.showSettings = true }
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.11))
                .cornerRadius(8)
            }

            // Drop Zone
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        vm.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: vm.isDropTargeted ? 2.5 : 1.5, dash: [6])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(vm.isDropTargeted ? Color.accentColor.opacity(0.08) : Color(NSColor.controlBackgroundColor))
                    )

                VStack(spacing: 5) {
                    Image(systemName: vm.selectedFiles.isEmpty ? "film.stack" : "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(vm.selectedFiles.isEmpty ? .secondary : .green)
                    Text(vm.selectedFiles.isEmpty ? "Arraste a pasta dos episódios (.mp4) ou o Roteiro (.pdf) aqui" : "\(vm.batchTitle) — \(vm.selectedFiles.count) episódio(s)")
                        .font(.system(size: 13, weight: .medium))
                    if !vm.selectedFiles.isEmpty {
                        Text(vm.selectedFiles.prefix(6).map { $0.lastPathComponent }.joined(separator: ", ") + (vm.selectedFiles.count > 6 ? " ..." : ""))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(10)
            }
            .frame(height: 82)
            .onDrop(of: [.fileURL], isTargeted: $vm.isDropTargeted) { providers in
                guard !vm.isRunning else { return false }
                var urls: [URL] = []
                let group = DispatchGroup()
                for p in providers {
                    group.enter()
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let u = url { urls.append(u) }
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    if !urls.isEmpty { vm.loadURLs(urls) }
                }
                return true
            }

            // Script Row
            HStack(spacing: 8) {
                Image(systemName: vm.scriptURL != nil ? "doc.text.fill" : "doc.text")
                    .foregroundColor(vm.scriptURL != nil ? .green : .secondary)
                if let sURL = vm.scriptURL {
                    Text("Roteiro: \(sURL.lastPathComponent) (\(vm.scriptEpisodeCount > 0 ? "\(vm.scriptEpisodeCount) episódios detectados" : "texto carregado"))")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Button("Remover") { vm.clearScript() }
                        .controlSize(.small)
                        .disabled(vm.isRunning)
                } else {
                    Text("Roteiro oficial (.pdf / .txt): não anexado (opcional, recomendado)")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Button("Anexar Roteiro") { vm.selectScript() }
                    .controlSize(.small)
                    .disabled(vm.isRunning)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(7)

            // Options & Run Button
            HStack(spacing: 16) {
                Toggle("Manter audio.m4a", isOn: $vm.exportAudio)
                    .toggleStyle(.checkbox)
                    .disabled(vm.isRunning)
                Toggle("Gerar grades visuais", isOn: $vm.exportContactSheets)
                    .toggleStyle(.checkbox)
                    .disabled(vm.isRunning)
                Spacer()
                if vm.isRunning {
                    Button("Cancelar", role: .destructive) { vm.cancel() }
                } else {
                    Button(action: { vm.startQC() }) {
                        Label("Iniciar QC", systemImage: "play.fill")
                            .padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.selectedFiles.isEmpty)
                }
            }

            // Progress
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: vm.progress)
                Text(vm.statusText)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }

            // Summary badges + quick buttons when finished
            if !vm.results.isEmpty && !vm.isRunning {
                let crit = vm.results.filter { $0.hasCritical }.count
                let att = vm.results.filter { $0.hasAttention }.count
                let subs = vm.results.reduce(0) { $0 + $1.subtitleTypos.count + $1.aiSubtitleIssues.count }

                HStack(spacing: 10) {
                    SummaryBadge(title: "Críticos", value: "\(crit)", color: crit > 0 ? .red : .green)
                    SummaryBadge(title: "Atenção", value: "\(att)", color: att > 0 ? .orange : .green)
                    SummaryBadge(title: "Legendas", value: "\(subs)", color: subs > 0 ? .blue : .green)
                    SummaryBadge(title: "Total", value: "\(vm.results.count)", color: .secondary)
                }

                HStack(spacing: 8) {
                    if vm.pdfURL != nil {
                        Button(action: { vm.selectedTab = 1 }) {
                            Label("Ver PDF aqui", systemImage: "doc.richtext")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button(action: { vm.copyWhatsApp() }) {
                        Label(vm.copiedToast ? "Copiado!" : "Copiar p/ WhatsApp", systemImage: vm.copiedToast ? "checkmark" : "doc.on.doc")
                    }
                    if let folder = vm.outputFolder {
                        Spacer()
                        Button(action: { NSWorkspace.shared.open(folder) }) {
                            Label("Abrir Pasta", systemImage: "folder")
                        }
                    }
                }
            }

            // Log console
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(vm.logLines.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(line.contains("CRÍTICO") ? .red : (line.contains("ATENÇÃO") ? .orange : .primary))
                                .id(idx)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                .onChange(of: vm.logLines.count) { _ in
                    if let last = vm.logLines.indices.last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }

            CodesLegendView()
        }
    }

    // MARK: Tab 1 - Embedded PDF Viewer

    private var pdfViewerTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let pdf = vm.pdfURL {
                HStack {
                    Text(pdf.lastPathComponent)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button(action: { NSWorkspace.shared.open(pdf) }) {
                        Label("Abrir no Pré-Visualização", systemImage: "arrow.up.right.square")
                    }
                    if let folder = vm.outputFolder {
                        Button(action: { NSWorkspace.shared.open(folder) }) {
                            Label("Pasta", systemImage: "folder")
                        }
                    }
                }
                PDFKitRepresentedView(url: pdf)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            } else {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary)
                    Text("Rode o QC na primeira aba para gerar e visualizar o relatório PDF aqui.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }

    // MARK: Tab 2 - WhatsApp Plain Text Preview

    private var whatsappTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !vm.whatsappText.isEmpty {
                HStack {
                    Text("Pronto para colar no WhatsApp")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button(action: { vm.copyWhatsApp() }) {
                        Label(vm.copiedToast ? "Copiado!" : "Copiar Tudo", systemImage: vm.copiedToast ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    if let txt = vm.txtURL {
                        Button(action: { NSWorkspace.shared.open(txt) }) {
                            Label("Abrir .txt", systemImage: "doc.plaintext")
                        }
                    }
                }
                TextEditor(text: .constant(vm.whatsappText))
                    .font(.system(size: 12, design: .monospaced))
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            } else {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary)
                    Text("Rode o QC na primeira aba para gerar o texto do WhatsApp.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }
}

// MARK: - Welcome / Onboarding Sheet

struct IntroOnboardingView: View {
    @Binding var hideOnLaunch: Bool
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AppLogoView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bem-vindo ao Novela QC v1.1")
                        .font(.system(size: 18, weight: .bold))
                    Text("Seu segundo par de olhos frame-perfect para novelas verticais")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Label("O que já funciona 100% offline (sem API Key):", systemImage: "film.stack")
                    .font(.system(size: 13, weight: .semibold))
                Text("• Detecta Media Pending / Media Offline, Black no export e Flash frames (frame a frame).\n• Detecta silêncios, suspeitas de plano sem cor (Log) e erros básicos de ortografia.\n• Gera Relatório PDF completo + Texto pronto para WhatsApp + Grades visuais.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .padding(.leading, 22)

                Label("Como deixar a revisão FODA (nível máximo):", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.orange)
                    .padding(.top, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Anexe o Roteiro oficial (.pdf ou .txt) — o app separa por episódio e cruza as legendas queimadas com o texto oficial.")
                    Text("2. Adicione sua Gemini API Key em \"Configurar IA\" — o app ouve o áudio completo de cada episódio e pega:")
                    Text("   • Voz do diretor vazando no set (comandos, deixas, voz-guia e efeitos feitos com a boca tipo \"turururu\") — ignorando grunhidos/reações naturais dos atores.\n   • Qualquer legenda queimada que não bate com o que foi falado no áudio (inversões de sentido, nomes trocados, falas sem legenda).")
                        .foregroundColor(.secondary)
                }
                .font(.system(size: 11.5))
                .padding(.leading, 22)
            }

            Divider()

            HStack {
                Toggle("Não mostrar esta tela ao abrir", isOn: $hideOnLaunch)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                Spacer()
                Button("Configurar API Key agora") { onOpenSettings() }
                Button("Começar") { onClose() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 540)
    }
}

// MARK: - AI Settings Sheet

struct AISettingsView: View {
    @ObservedObject var vm: QCViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "sparkles")
                    .font(.system(size: 18))
                    .foregroundColor(.accentColor)
                Text("Configurações de Auditoria com IA (Gemini)")
                    .font(.system(size: 16, weight: .bold))
            }

            Text("Com uma Gemini API Key, o Novela QC ouve o áudio de cada episódio e cruza com as legendas queimadas + roteiro para pegar vazamentos do diretor e legendas erradas.")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Gemini API Key")
                    .font(.system(size: 12, weight: .semibold))
                SecureField("Cole sua chave AIza... aqui", text: $vm.geminiApiKey)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Text("Salva apenas localmente neste Mac.")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Obter chave grátis no Google AI Studio") {
                        if let u = URL(string: "https://aistudio.google.com/apikey") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nome do Diretor (no relatório)")
                        .font(.system(size: 12, weight: .semibold))
                    TextField("Ex: Fábio", text: $vm.directorName)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Modelo Gemini")
                        .font(.system(size: 12, weight: .semibold))
                    Picker("", selection: $vm.geminiModel) {
                        Text("gemini-2.5-flash (Recomendado)").tag("gemini-2.5-flash")
                        Text("gemini-2.5-pro (Mais profundo)").tag("gemini-2.5-pro")
                    }
                    .labelsHidden()
                }
            }

            Divider()

            HStack {
                if vm.hasApiKey {
                    Button("Limpar Chave", role: .destructive) { vm.geminiApiKey = "" }
                }
                Spacer()
                Button("Salvar e Fechar") { onClose() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - About Sheet

struct AboutView: View {
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            AppLogoView()
                .scaleEffect(1.45)
                .padding(.top, 10)

            VStack(spacing: 3) {
                Text("Novela QC")
                    .font(.system(size: 20, weight: .bold))
                Text("Versão 1.1 • Universal (Apple Silicon & Intel)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Divider()

            VStack(spacing: 6) {
                Text("Criado por Marcos Mondoni")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("em conjunto com Antigravity (Google DeepMind) ♥")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
            }
            .multilineTextAlignment(.center)

            Text("QC técnico frame-perfect para novelas verticais:\nMedia Pending/Offline, Black, Flash frames, Silêncios,\nCorreção de cor/Log, Auditoria IA de Áudio e Legendas × Roteiro.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)

            Button("Fechar") { onClose() }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 410)
    }
}

struct SummaryBadge: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(color.opacity(0.10))
        .cornerRadius(7)
    }
}

// MARK: - App Entry Point

@main
struct NovelaQCApp: App {
    init() {
        let args = CommandLine.arguments
        if args.count >= 4 && args[1] == "--cli" {
            runHeadlessCLI(inputPath: args[2], outPath: args[3])
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Sobre o Novela QC") {
                    NotificationCenter.default.post(name: Notification.Name("OpenAboutNovelaQC"), object: nil)
                }
            }
        }
    }
}

private func runHeadlessCLI(inputPath: String, outPath: String) {
    let fm = FileManager.default
    let inURL = URL(fileURLWithPath: inputPath)
    let outRoot = URL(fileURLWithPath: outPath)
    try? fm.createDirectory(at: outRoot, withIntermediateDirectories: true)

    var files: [URL] = []
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: inURL.path, isDirectory: &isDir), isDir.boolValue {
        if let items = try? fm.contentsOfDirectory(at: inURL, includingPropertiesForKeys: nil) {
            files = items.filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    } else {
        files = [inURL]
    }

    let opts = QCOptions(exportAudio: false, exportContactSheets: true)
    var results: [EpisodeQCResult] = []
    for f in files {
        let name = (f.lastPathComponent as NSString).deletingPathExtension
        do {
            let r = try QCEngine.analyzeEpisode(url: f, outputDir: outRoot.appendingPathComponent(name), options: opts)
            results.append(r)
            print("CLI OK: \(r.fileName) | MP:\(r.mediaPending.count) BLK:\(r.blackFrames.count) FLSH:\(r.flashFrames.count) SIL:\(r.silences.count) LEG:\(r.subtitleTypos.count)")
        } catch {
            print("CLI ERROR \(f.lastPathComponent): \(error)")
        }
    }
    let title = inURL.lastPathComponent
    let wa = ReportGenerator.generateWhatsAppText(results: results, batchName: title)
    try? wa.write(to: outRoot.appendingPathComponent("QC_WhatsApp.txt"), atomically: true, encoding: .utf8)
    let ok = ReportGenerator.generatePDF(results: results, batchName: title, to: outRoot.appendingPathComponent("QC_Relatorio.pdf"))
    print("PDF generated: \(ok) | TXT generated: true")
}
