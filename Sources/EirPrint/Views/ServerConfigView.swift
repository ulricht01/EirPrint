import SwiftUI
import EirPrintCore

struct ServerConfigView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("On-Premise Print Server") {
                Picker("Protocol", selection: $state.profile.protocolType) {
                    ForEach(PrintProtocol.allCases) { proto in
                        Text(proto.rawValue).tag(proto)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: state.profile.protocolType) { _, newValue in
                    state.profile.serverPort = newValue.defaultPort
                }

                TextField("Server Host / IP (e.g. uniflow.corp.local)", text: $state.profile.serverHost)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    TextField("Port", value: $state.profile.serverPort, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                    TextField("Queue / Share Name (e.g. FollowMe)", text: $state.profile.queueName)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Section("Windows Compatibility Options") {
                Toggle("Inject Windows @PJL USERNAME / HOSTNAME headers", isOn: $state.profile.injectPJLHeaders)
                Text("Leave off for raw PDF queues unless your print server requires PJL wrappers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if state.profile.protocolType == .lpd {
                    Toggle("Bind RFC 1179 privileged source port (721–731) when running via CUPS", isOn: $state.profile.usePrivilegedLPDPort)
                }
            }

            Section("macOS Virtual Printer (Cmd+P)") {
                HStack {
                    Button(state.printerInstalled ? "Reinstall 'EirPrint' Virtual Printer" : "Install 'EirPrint' Virtual Printer") {
                        state.installVirtualPrinter()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.isBusy)

                    Button("Send Test PDF Page") {
                        state.sendTestPage()
                    }
                    .disabled(state.isBusy)
                }
                Text("Installs the PDF CUPS backend into /usr/libexec/cups/backend/eirprint (requires one-time admin approval).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
