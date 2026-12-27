import Foundation
import Testing
@testable import ChurnAPI

@Suite struct InvitationTests {
    @Test func theLinkSaysWhichChurnAndCarriesThePass() throws {
        let link = try #require(URL(string: "churn://connect?server=http%3A%2F%2Fmini.local%3A4000&pass=aB-_9"))
        let invitation = try #require(Invitation(url: link))
        #expect(invitation.server.absoluteString == "http://mini.local:4000")
        #expect(invitation.pass == "aB-_9")
    }

    @Test(arguments: [
        "churn://connect?server=http://mini.local:4000", "churn://connect?pass=x", "churn://connect?server=file:///etc&pass=x",
        "churn://connect?server=http://a@mini.local&pass=x", "churn://play/j1", "https://connect?server=http://a.local&pass=x",
    ])
    func anythingElseIsNotAnInvitation(_ link: String) throws {
        #expect(Invitation(url: try #require(URL(string: link))) == nil)
    }

    /// Any web page can open the link, so it mustn't sign anyone in elsewhere.
    @Test(arguments: ["https://evil.example", "http://a.local.evil.example", "http://203.0.113.9:4000"])
    func anInvitationNeverLeadsAwayFromHome(_ server: String) throws {
        #expect(Invitation(url: try #require(URL(string: "churn://connect?server=\(server)&pass=x"))) == nil)
    }

    @Test func onlyAnAddressAtHomeCountsAsAMacAtHome() {
        #expect(HomeChurn.address("http://Alexs-Mac-mini.local:4000/")?.absoluteString == "http://Alexs-Mac-mini.local:4000")
        for bad in [nil, "", "http://evil.example", "http://a.local@evil.example", "ftp://mini.local"] {
            #expect(HomeChurn.address(bad) == nil)
        }
        #expect(HomeChurn.macName(URL(string: "http://Alexs-Mac-mini.local:4000")!) == "Alexs Mac mini")
        #expect(HomeChurn.macName(URL(string: "https://churn.test")!) == nil)
    }
}
