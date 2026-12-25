import AppKit
import XCTest

@testable import Sprint

final class SettingsLifecycleTests: XCTestCase {
    func testManualLaunchOpensOverviewAndExplicitSetupOpensConnections() {
        XCTAssertEqual(SettingsRoute.launchPage(arguments: [], event: nil), .overview)
        XCTAssertEqual(SettingsRoute.launchPage(arguments: [], event: openEvent()), .overview)
        XCTAssertEqual(SettingsRoute.launchPage(arguments: ["--settings"], event: nil), .connections)
    }

    func testLoginAndUpdaterLaunchesStayInBackground() {
        let login = openEvent()
        login.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        XCTAssertNil(SettingsRoute.launchPage(arguments: [], event: login))
        XCTAssertNil(SettingsRoute.launchPage(arguments: ["--background"], event: openEvent()))
        XCTAssertNil(
            SettingsRoute.launchPage(
                arguments: ["--sprint-update-ready", UUID().uuidString], event: openEvent()))
    }

    func testReopenPreservesSelectionAndModalEditsBlockNavigation() {
        let route = SettingsRoute()
        route.select(nil, blocked: false)
        XCTAssertEqual(route.page, .overview)
        route.select(.agents, blocked: false)
        route.select(nil, blocked: false)
        XCTAssertEqual(route.page, .agents)
        route.select(.connections, blocked: false)
        route.select(.updates, blocked: true)
        XCTAssertEqual(route.page, .connections)
        route.select(.updates, blocked: false)
        XCTAssertEqual(route.page, .updates)
    }

    private func openEvent() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: kAEOpenApplication, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }
}
