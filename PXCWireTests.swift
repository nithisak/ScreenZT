import XCTest
@testable import PXCWire

final class PXCWireTests: XCTestCase {
    func testPXCFramingIsLittleEndianAndXOR() throws {
        let encoded = PXCFrame(0x70000010, Data("abc".utf8)).encode()
        XCTAssertEqual(Array(encoded.prefix(4)), [0x10, 0, 0, 0x70])
        XCTAssertEqual(Array(encoded[4..<8]), [19, 0, 0, 0])
        var parser = PXCFrameStream()
        parser.append(encoded.prefix(7))
        XCTAssertNil(try parser.next())
        parser.append(encoded.dropFirst(7))
        XCTAssertEqual(try parser.next(), PXCFrame(0x70000010, Data("abc".utf8)))
        XCTAssertNil(try parser.next())
    }
    func testPXCRejectsBadMagic() {
        var invalid = [UInt8](PXCFrame(16).encode())
        invalid[8] ^= 0x01
        var stream = PXCFrameStream()
        stream.append(Data(invalid))
        XCTAssertThrowsError(try stream.next())
    }
    func testMultipleMediaRequests() throws {
        let a = MediaRequest(16, token: 19, body: Data([1,2,3,4]))
        let b = MediaRequest(114)
        var stream = MediaRequestStream()
        stream.append(a.encode() + b.encode())
        XCTAssertEqual(try stream.next(), a)
        XCTAssertEqual(try stream.next(), b)
    }
    func testPairing() {
        let qr = BikePairing.parse("https://www.carbit.com.cn/?ssid=ZT_TEST&pwd=p%40ssword&action=9&modelid=21340")
        XCTAssertEqual(qr?.ssid, "ZT_TEST")
        XCTAssertEqual(qr?.password, "p@ssword")
        XCTAssertEqual(qr?.modelID, "21340")
        XCTAssertTrue(qr?.isWiFiDirect == true)
        XCTAssertNil(BikePairing.parse("not a QR"))
    }
}
