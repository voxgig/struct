import XCTest

@testable import VoxgigStruct

// A native value is outside the JSON corpus. struct carries it without reading
// it, compares it by reference, and reads it as a function.
final class NativeTests: XCTestCase {
  private final class Transport {}

  func testCarriesTheValue() {
    let transport = Transport()
    let v = Value.nat(transport)
    XCTAssertTrue(v.isNative)
    XCTAssertTrue((v.asNative as AnyObject) === transport)
    XCTAssertNil(Value.string("x").asNative)
    XCTAssertFalse(Value.function { _, v, _, _ in v }.isNative)
  }

  func testReadsAsAFunction() {
    let v = Value.nat(Transport())
    XCTAssertTrue(v.isFunction)
    XCTAssertTrue(isfunc(v))
    XCTAssertEqual(T_scalar | T_function, typify(v))
    XCTAssertEqual("function", typename(typify(v)))
    XCTAssertFalse(v.isNode)
  }

  func testComparesByReference() {
    let transport = Transport()
    let v = Value.nat(transport)
    XCTAssertEqual(v, v)
    XCTAssertNotEqual(v, Value.nat(transport))
    XCTAssertNotEqual(v, Value.null)
  }

  func testCloneSharesIt() {
    let v = Value.nat(Transport())
    let copy = clone(.map([("t", v)]))
    XCTAssertEqual(v, getprop(copy, .string("t")))
  }

  func testRendersAsAFunction() {
    let data = Value.map([("t", Value.nat(Transport()))])
    XCTAssertEqual("{t:<function>}", stringify(data))
    XCTAssertEqual(#"{"t":"<function>"}"#, jsonify(data, indent: 0))
    XCTAssertEqual(.string("x<function>"), inject(.string("x`t`"), data))
  }

  func testMergeKeepsIt() {
    let v = Value.nat(Transport())
    let out = merge(.list([.map([("t", .map([("a", .int(1))]))]), .map([("t", v)])]))
    XCTAssertEqual(v, getprop(out, .string("t")))
  }

  func testValidateTakesItAsAFunction() throws {
    let data = Value.map([("t", Value.nat(Transport()))])
    XCTAssertNoThrow(try validate(data, try JSON.parse(#"{"t":"`$FUNCTION`"}"#)))
    XCTAssertThrowsError(try validate(data, try JSON.parse(#"{"t":"`$MAP`"}"#)))
  }
}
