import SwiftUI
import UniformTypeIdentifiers
import EirPrintCore

struct QueueLogsView: View {
    @EnvironmentObject var state: AppState
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 12) {
            dropZone

            HStack {
                Text("Recent Print Jobs (\(state.jobs.count))")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    state.refreshJobs()
                }
                Button("Clear") {
                    state.clearJobs()
                }
                .disabled(state.jobs.isEmpty)
            }

            if state.jobs.isEmpty {
                ContentUnavailableView(
                    "No Print Jobs Yet",
                    systemImage: "tray",
                    description: Text("Print from any app using Cmd+P → EirPrint, or drop a PDF above.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(state.jobs) { job in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: job.success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(job.success ? .green : .red)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(job.title)
                                    .font(.subheadline.bold())
                                Spacer()
                                Text(job.timestamp, style: .time)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("User: \(job.spoofedUser)  •  Host: \(job.spoofedHost)  •  \(job.protocolName) → \(job.server)/\(job.queue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(job.message)
                                .font(.caption)
                                .foregroundStyle(job.success ? Color.secondary : Color.red)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.bordered)
            }
        }
    }

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary.opacity(0.4))
                .background(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                Image(systemName: "arrow.down.doc")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text("Drop a PDF file here to print directly")
                        .font(.subheadline.bold())
                    Text("Or choose File → Print (Cmd+P) → EirPrint in any macOS app")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choose File…") {
                    pickFile()
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 68)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    Task { @MainActor in
                        state.sendFile(url: url)
                    }
                }
            }
            return true
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            state.sendFile(url: url)
        }
    }
}
