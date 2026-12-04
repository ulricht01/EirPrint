import SwiftUI
import EirPrintCore

@MainActor
final class AppState: ObservableObject {
    @Published var profile: PrintProfile
    @Published var password: String
    @Published var jobs: [PrintJobRecord] = []
    @Published var printerInstalled: Bool = false

    @Published var statusBanner: String?
    @Published var statusIsError: Bool = false
    @Published var isBusy: Bool = false

    init() {
        let loaded = ProfileStore.load()
        self.profile = loaded
        self.password = KeychainStore.loadPassword(account: loaded.username) ?? ""
        self.jobs = JobLogger.loadAll()
        self.printerInstalled = CUPSInstaller.isInstalled
    }

    func saveSettings() {
        do {
            try ProfileStore.save(profile)
            if !profile.username.isEmpty && !password.isEmpty {
                try KeychainStore.savePassword(password, account: profile.username)
                KeychainStore.saveBackendSecret(password, forAccount: profile.username)
            }
            setStatus("Settings saved.", isError: false)
        } catch {
            setStatus("Failed to save settings: \(error.localizedDescription)", isError: true)
        }
    }

    func testLDAPLogin() {
        saveSettings()
        isBusy = true
        Task {
            let result = await DomainAuthService.testLDAPLogin(profile: profile, password: password)
            isBusy = false
            setStatus(result.message, isError: !result.success)
        }
    }

    func acquireKerberos() {
        saveSettings()
        isBusy = true
        Task {
            let result = await DomainAuthService.acquireKerberosTicket(
                username: profile.username,
                domain: profile.domain,
                password: password
            )
            isBusy = false
            setStatus(result.message, isError: !result.success)
        }
    }

    func installVirtualPrinter() {
        saveSettings()
        guard let backendPath = resolveResource(name: "eirprint-backend", fallbackRelative: ".build/release/eirprint-backend") ??
                resolveResource(name: "eirprint-backend", fallbackRelative: ".build/debug/eirprint-backend") else {
            setStatus("Could not locate eirprint-backend binary. Run ./scripts/build_app.sh first.", isError: true)
            return
        }
        guard let ppdPath = resolveResource(name: "EirPrint.ppd", fallbackRelative: "Resources/EirPrint.ppd") else {
            setStatus("Could not locate EirPrint.ppd.", isError: true)
            return
        }

        isBusy = true
        Task {
            let result = await CUPSInstaller.installVirtualPrinter(
                backendSourcePath: backendPath,
                ppdSourcePath: ppdPath,
                profile: profile
            )
            isBusy = false
            printerInstalled = CUPSInstaller.isInstalled
            setStatus(result.message, isError: !result.success)
        }
    }

    func sendTestPage() {
        saveSettings()
        let pdf = CUPSInstaller.generateTestPDF(
            username: profile.formattedUsername.isEmpty ? "UNCONFIGURED" : profile.formattedUsername,
            hostname: profile.sanitizedHostname
        )
        sendData(pdf, title: "EirPrint Test Page")
    }

    func sendFile(url: URL) {
        saveSettings()
        do {
            let data = try Data(contentsOf: url)
            sendData(data, title: url.lastPathComponent)
        } catch {
            setStatus("Could not read file: \(error.localizedDescription)", isError: true)
        }
    }

    func refreshJobs() {
        jobs = JobLogger.loadAll()
        printerInstalled = CUPSInstaller.isInstalled
    }

    func clearJobs() {
        JobLogger.clear()
        jobs = []
    }

    private func sendData(_ data: Data, title: String) {
        guard !profile.serverHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setStatus("Please enter your Print Server Host first.", isError: true)
            return
        }

        // macOS `/usr/libexec/cups/backend/smb` is 0700 root:wheel, so SMB jobs must go through CUPS (`lp -d EirPrint`).
        if profile.protocolType == .smb {
            guard CUPSInstaller.isInstalled else {
                setStatus("For SMB printing, click 'Install EirPrint Virtual Printer' first so CUPS can run the SMB backend.", isError: true)
                return
            }
            isBusy = true
            Task.detached(priority: .userInitiated) {
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("eirprint-\(UUID().uuidString).pdf")
                do {
                    try data.write(to: tempURL)
                    defer { try? FileManager.default.removeItem(at: tempURL) }
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/lp")
                    proc.arguments = ["-d", CUPSInstaller.printerName, "-t", title, tempURL.path]
                    let errPipe = Pipe()
                    proc.standardError = errPipe
                    try proc.run()
                    proc.waitUntilExit()
                    let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    try? await Task.sleep(for: .seconds(1.5))
                    await MainActor.run {
                        self.isBusy = false
                        self.refreshJobs()
                        if proc.terminationStatus == 0 {
                            self.setStatus("Submitted '\(title)' to CUPS SMB queue.", isError: false)
                        } else {
                            self.setStatus("CUPS submission failed: \(errStr)", isError: true)
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.isBusy = false
                        self.setStatus("Failed to submit job: \(error.localizedDescription)", isError: true)
                    }
                }
            }
            return
        }

        isBusy = true
        let jobId = String(Int.random(in: 100...999))
        Task {
            do {
                let record = try await PrintDispatcher.dispatch(
                    profile: profile,
                    password: password,
                    jobId: jobId,
                    jobTitle: title,
                    rawPayload: data
                )
                isBusy = false
                refreshJobs()
                setStatus("Sent '\(title)' (\(record.byteCount) bytes) as \(record.spoofedUser).", isError: false)
            } catch {
                isBusy = false
                refreshJobs()
                setStatus("Print failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func setStatus(_ msg: String, isError: Bool) {
        statusBanner = msg
        statusIsError = isError
    }

    private func resolveResource(name: String, fallbackRelative: String) -> String? {
        if let bundleRes = Bundle.main.resourceURL?.appendingPathComponent(name),
           FileManager.default.fileExists(atPath: bundleRes.path) {
            return bundleRes.path
        }
        let cwdPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(fallbackRelative)
        if FileManager.default.fileExists(atPath: cwdPath.path) {
            return cwdPath.path
        }
        return nil
    }
}

@main
struct EirPrintApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("EirPrint — Windows Domain Print Bridge") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 680, minHeight: 540)
        }
        .windowResizability(.contentSize)

        MenuBarExtra("EirPrint", systemImage: state.printerInstalled ? "printer.filled.and.paper" : "printer") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Identity: \(state.profile.formattedUsername.isEmpty ? "Not set" : state.profile.formattedUsername)")
                    .font(.caption)
                Text("PC Name: \(state.profile.sanitizedHostname)")
                    .font(.caption)
                Text("Server: \(state.profile.serverHost.isEmpty ? "Not set" : "\(state.profile.serverHost):\(state.profile.serverPort)")")
                    .font(.caption)
                Divider()
                Button("Send Test Page") {
                    state.sendTestPage()
                }
                .disabled(state.isBusy)
                Button("Refresh Logs") {
                    state.refreshJobs()
                }
                Divider()
                Button("Quit EirPrint") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .padding(8)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            TabView {
                IdentityView()
                    .tabItem {
                        Label("Domain Identity", systemImage: "person.badge.key")
                    }
                ServerConfigView()
                    .tabItem {
                        Label("Print Server", systemImage: "server.rack")
                    }
                QueueLogsView()
                    .tabItem {
                        Label("Queue & Print File", systemImage: "doc.text.magnifyingglass")
                    }
            }
            .padding()

            if let banner = state.statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: state.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(state.statusIsError ? .red : .green)
                    Text(banner)
                        .font(.callout)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") {
                        state.statusBanner = nil
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(state.statusIsError ? Color.red.opacity(0.1) : Color.green.opacity(0.1))
            }
        }
    }

    private var headerBar: some View {
        HStack {
            Image(systemName: "printer.dotmatrix.filled.and.paper")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("EirPrint")
                    .font(.headline)
                Text(state.printerInstalled ? "Virtual Printer 'EirPrint' is installed in macOS" : "Virtual Printer not installed yet")
                    .font(.caption)
                    .foregroundStyle(state.printerInstalled ? .green : .orange)
            }
            Spacer()
            if state.isBusy {
                ProgressView()
                    .scaleEffect(0.75)
            }
            Button("Save") {
                state.saveSettings()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
