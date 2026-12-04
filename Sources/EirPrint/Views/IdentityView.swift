import SwiftUI
import EirPrintCore

struct IdentityView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("Windows Domain Account") {
                TextField("Domain (e.g. CORP or corp.local)", text: $state.profile.domain)
                    .textFieldStyle(.roundedBorder)
                TextField("Username (e.g. jdoe)", text: $state.profile.username)
                    .textFieldStyle(.roundedBorder)
                SecureField("Domain Password (stored in Keychain)", text: $state.password)
                    .textFieldStyle(.roundedBorder)

                Picker("Username Format Sent to Server", selection: $state.profile.usernameFormat) {
                    ForEach(UsernameFormat.allCases) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("Preview sent in print job:")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(state.profile.formattedUsername.isEmpty ? "—" : state.profile.formattedUsername)
                        .font(.system(.body, design: .monospaced))
                        .bold()
                }
            }

            Section("Spoofed Windows Workstation") {
                TextField("Windows PC Name (e.g. DESKTOP-WIN10)", text: $state.profile.windowsHostname)
                    .textFieldStyle(.roundedBorder)
                Text("Sent as the originating host (`H` in LPD control file / IPP host attribute).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Active Directory / LDAP Verification (Optional)") {
                TextField("AD / LDAP Server (e.g. dc01.corp.local)", text: $state.profile.ldapServer)
                    .textFieldStyle(.roundedBorder)
                Toggle("Use LDAPS (Port 636)", isOn: $state.profile.useLDAPS)
                Toggle("Allow Self-Signed AD Certificate", isOn: $state.profile.allowSelfSignedTLS)

                HStack {
                    Button("Test AD / LDAP Login") {
                        state.testLDAPLogin()
                    }
                    .disabled(state.isBusy)

                    Button("Acquire Kerberos Ticket (kinit)") {
                        state.acquireKerberos()
                    }
                    .disabled(state.isBusy)
                }
            }
        }
        .formStyle(.grouped)
    }
}
