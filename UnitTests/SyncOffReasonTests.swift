//
//  SyncOffReasonTests.swift
//  UnitTests
//

import CloudKit
import Testing
@testable import catalogue_it

struct SyncOffReasonTests {
    @Test("Only an account the user or a restriction turned off is reported", arguments: [
        (CKAccountStatus.noAccount, SyncOffReason.accountOff),
        (.restricted, .restricted),
        (.available, nil),
        (.temporarilyUnavailable, nil),
        (.couldNotDetermine, nil),
    ] as [(CKAccountStatus, SyncOffReason?)])
    func reason(status: CKAccountStatus, expected: SyncOffReason?) {
        #expect(SyncOffReason(status) == expected)
    }

    @Test("A failed status check isn't reported")
    func failedCheck() {
        #expect(SyncOffReason(nil) == nil)
    }
}
