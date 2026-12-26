import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct FormattingTests {
    @Test func sizeFormatting() {
        #expect(Formatting.size(0) == "0 B")
        #expect(Formatting.size(512) == "512 B")
        #expect(Formatting.size(1024) == "1.0 KB")
        #expect(Formatting.size(4_400_000) == "4.2 MB")
        #expect(Formatting.size(110 * 1_073_741_824) == "110.0 GB")
    }

    @Test func dateFormatting() {
        #expect(Formatting.date(nil) == "—")
        #expect(!Formatting.date(Date(timeIntervalSince1970: 1_768_000_000)).isEmpty)
    }

    @Test func rateFormatting() {
        #expect(Formatting.rate(.infinity) == "")
        #expect(Formatting.rate(Double(UInt64.max)) == "")
        #expect(Formatting.rate(0) == "")
        #expect(Formatting.rate(2048) == "2.0 KB/s")
    }
}
