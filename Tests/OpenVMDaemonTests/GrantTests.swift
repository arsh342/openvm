// Per-VM grants: a setting that is off stops its flow in the host, whichever client asks.
import Foundation
import OpenVMCore
import Testing

@testable import OpenVMHost

struct GrantTests {
    /// A record as vms.json holds one; nil leaves the field out.
    private func record(clipboardSync: Bool? = nil, printing: Bool? = nil) -> VmRecord {
        var fields = [
            #""uuid":"U","name":"win","state":"running","cpus":2,"memoryMB":2048"#,
            #""bootMode":"windows","createdAt":"2026-01-01T00:00:00Z""#,
        ]
        if let clipboardSync { fields.append("\"clipboardSync\":\(clipboardSync)") }
        if let printing { fields.append("\"printing\":\(printing)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        return try! JSONDecoder().decode(VmRecord.self, from: Data(json.utf8))
    }

    /// Before this check only the app's window asked the policy; `openvmctl clipboard pull` read a guest whose
    /// clipboard was turned off.
    @Test func clipboardOpsAreRefusedWhenTheClipboardIsOff() {
        #expect(clipboardRefusal(record(clipboardSync: false)) != nil)
        #expect(clipboardRefusal(record(clipboardSync: true)) == nil)
        #expect(clipboardRefusal(record()) == nil)  // a Windows record without the field shares
    }

    @Test func printerOpsAreRefusedWhenPrintingIsOff() {
        #expect(printerRefusal(record(printing: false)) != nil)
        #expect(printerRefusal(record()) == nil)
    }

    /// Printing on: the guest gets the Mac's printers and its jobs are collected.
    @Test func aPrintingGuestGetsTheHostsPrinters() {
        let host = PrinterBridge.Published(printers: ["Epson"], defaultPrinter: "Epson")
        let plan = PrinterBridge.plan(host: host, printsJobs: true)
        #expect(plan.publish == host)
        #expect(plan.collect)
    }

    /// Printing off: the guest is sent an empty list, which removes the queues openVM made in it, and is never
    /// asked for jobs.
    @Test func aGuestWithPrintingOffGetsNoPrintersAndNoCollection() {
        let host = PrinterBridge.Published(printers: ["Epson"], defaultPrinter: "Epson")
        let plan = PrinterBridge.plan(host: host, printsJobs: false)
        #expect(plan.publish == PrinterBridge.Published(printers: [], defaultPrinter: nil))
        #expect(!plan.collect)
    }

    /// A Mac with no printers costs nothing per tick: there is nothing to collect.
    @Test func aHostWithNoPrintersCollectsNothing() {
        let plan = PrinterBridge.plan(host: .init(printers: [], defaultPrinter: nil), printsJobs: true)
        #expect(!plan.collect)
    }
}
