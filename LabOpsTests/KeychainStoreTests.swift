import Foundation
import Testing
@testable import LabOps

@Suite(.serialized)
struct KeychainStoreTests {
    let store = KeychainStore(service: "com.example.labops.tests.\(UUID().uuidString)")

    @Test func roundTripUpdateAndDelete() throws {
        #expect(try store.read(.address) == nil)
        try store.write("https://one.example.ts.net/", for: .address)
        #expect(try store.read(.address) == "https://one.example.ts.net/")
        try store.write("https://two.example.ts.net/", for: .address)
        #expect(try store.read(.address) == "https://two.example.ts.net/")
        try store.delete(.address)
        #expect(try store.read(.address) == nil)
    }

    @Test func accountsAreSeparate() throws {
        try store.write("addr", for: .address)
        try store.write("key", for: .accessKey)
        #expect(try store.read(.address) == "addr")
        #expect(try store.read(.accessKey) == "key")
        try store.delete(.address)
        try store.delete(.accessKey)
        try store.delete(.accessKey) // deleting a missing item is not an error
    }
}
