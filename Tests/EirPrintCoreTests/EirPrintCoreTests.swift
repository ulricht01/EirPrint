import Foundation
import Testing
@testable import EirPrintCore

@Suite("EirPrintCore Tests")
struct EirPrintCoreTests {
    @Test("Username formatting supports DOMAIN\\user, user@domain, and usernameOnly")
    func testUsernameFormatting() {
        var profile = PrintProfile(domain: "ACME", username: "jdoe", usernameFormat: .domainBackslashUser)
        #expect(profile.formattedUsername == "ACME\\jdoe")

        profile.usernameFormat = .userAtDomain
        #expect(profile.formattedUsername == "jdoe@ACME")

        profile.usernameFormat = .usernameOnly
        #expect(profile.formattedUsername == "jdoe")
    }

    @Test("LPD control file includes spoofed Windows hostname and domain user")
    func testLPDControlFile() {
        let data = LPDClient.buildControlFile(
            jobNumber: 42,
            hostname: "WIN-PC-09",
            username: "ACME\\jdoe",
            jobTitle: "Quarterly Report.pdf"
        )
        let text = String(data: data, encoding: .utf8) ?? ""
        #expect(text.contains("HWIN-PC-09\n"))
        #expect(text.contains("PACME\\jdoe\n"))
        #expect(text.contains("JQuarterly Report.pdf\n"))
        #expect(text.contains("ldfA042WIN-PC-09\n"))
    }

    @Test("IPP Print-Job packet encodes requesting-user-name and job-originating-host-name")
    func testIPPEncoding() {
        let pdf = Data("%PDF-1.4\n".utf8)
        let packet = IPPClient.encodePrintJobRequest(
            printerURI: "ipp://print.acme.local:631/printers/FollowMe",
            username: "ACME\\jdoe",
            hostname: "WIN-PC-09",
            jobTitle: "Test.pdf",
            documentFormat: "application/pdf",
            payload: pdf
        )
        let latin = String(data: packet, encoding: .isoLatin1) ?? ""
        #expect(packet.starts(with: [0x02, 0x00, 0x00, 0x02]))
        #expect(latin.contains("requesting-user-name"))
        #expect(latin.contains("ACME\\jdoe"))
        #expect(latin.contains("job-originating-host-name"))
        #expect(latin.contains("WIN-PC-09"))
        #expect(latin.contains("application/pdf"))
    }

    @Test("PJLWrapper detects PDF and wraps with PJL when enabled")
    func testPJLWrapper() {
        let pdf = Data("%PDF-1.4\nhello".utf8)
        let unchanged = PJLWrapper.wrapIfNeeded(
            data: pdf,
            username: "ACME\\jdoe",
            hostname: "WIN-PC-09",
            jobTitle: "Doc.pdf",
            enabled: false
        )
        #expect(unchanged == pdf)

        let wrapped = PJLWrapper.wrapIfNeeded(
            data: pdf,
            username: "ACME\\jdoe",
            hostname: "WIN-PC-09",
            jobTitle: "Doc.pdf",
            enabled: true
        )
        let str = String(decoding: wrapped, as: UTF8.self)
        #expect(str.contains("@PJL SET USERNAME=\"ACME\\jdoe\""))
        #expect(str.contains("@PJL SET HOSTNAME=\"WIN-PC-09\""))
        #expect(str.contains("@PJL ENTER LANGUAGE=PDF"))
    }

    @Test("PrintProfile round-trips through JSON")
    func testProfileCodable() throws {
        let original = PrintProfile(
            domain: "CORP",
            username: "alice",
            usernameFormat: .userAtDomain,
            windowsHostname: "DESKTOP-123",
            protocolType: .lpd,
            serverHost: "uniflow.corp.local",
            serverPort: 515,
            queueName: "SecurePrint",
            injectPJLHeaders: false
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PrintProfile.self, from: data)
        #expect(decoded == original)
    }
}
