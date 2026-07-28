import Testing
@testable import sshCMModels

@Suite("SSHHost – copyable address")
struct CopyableAddressTests {

    @Test func prefersHostName() {
        let host = SSHHost(aliases: ["web"], hostName: "10.0.0.5")
        #expect(host.copyableAddress == "10.0.0.5")
    }

    @Test func fallsBackToPrimaryAliasWithoutHostName() {
        let host = SSHHost(aliases: ["web", "www"], hostName: nil)
        #expect(host.copyableAddress == "web")
    }

    @Test func fallsBackWhenHostNameIsBlank() {
        let host = SSHHost(aliases: ["web"], hostName: "   ")
        #expect(host.copyableAddress == "web")
    }

    @Test func trimsSurroundingWhitespace() {
        let host = SSHHost(aliases: ["web"], hostName: "  10.0.0.5  ")
        #expect(host.copyableAddress == "10.0.0.5")
    }

    @Test func nilWhenNeitherIsUsable() {
        let host = SSHHost(aliases: [], hostName: nil)
        #expect(host.copyableAddress == nil)
    }
}
