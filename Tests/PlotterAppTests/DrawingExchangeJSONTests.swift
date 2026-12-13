import Foundation
import PortraitCore
import Testing

@Suite("Strict exchange JSON")
struct DrawingExchangeJSONTests {
  @Test("Plain and escaped UTF-8 strings retain Foundation's decoded values", arguments: [
    #"{"plain":"coordinates","empty":"","unicode":"照片 😀 café"}"#,
    #"{"\u0078":1,"quoted\"key":"slash\\ and \n and \t","pair":"\uD83D\uDE00"}"#,
    #"{"nested":[{"x":1,"y":2},{"x":3,"y":4}],"x":5}"#,
  ])
  func validStrings(json: String) throws {
    let bytes = Data(json.utf8)
    let actual = try ExchangeJSON.validate(bytes)
    let expected = try JSONSerialization.jsonObject(with: bytes) as! NSDictionary
    #expect(NSDictionary(dictionary: actual) == expected)
  }

  @Test("Duplicate decoded keys and malformed strings remain rejected", arguments: [
    #"{"x":1,"x":2}"#,
    #"{"x":1,"\u0078":2}"#,
    #"{"\u0078":1,"x":2}"#,
    #"{"café":1,"caf\u00e9":2}"#,
    #"{"outer":[{"x":1,"\u0078":2}]}"#,
    #"{"x":"\q"}"#,
    #"{"x":"\u12"}"#,
    #"{"x":"\uD800"}"#,
    #"{"x":"unterminated}"#,
    "{\"x\":\"literal\nnewline\"}",
    #"{"x":1e999}"#,
    #"{"x":1} false"#,
  ])
  func invalidStrings(json: String) {
    #expect(throws: (any Error).self) { try ExchangeJSON.validate(Data(json.utf8)) }
  }

  @Test("Raster values, literals and structural delimiters accept exactly JSON whitespace",
    arguments: [" ", "\t", "\r", "\n", "\r\n\t "])
  func scalarDelimiters(space: String) throws {
    let json = #"{"samples" : [0 , -0.35 , 1e-6 , 1 ] , "settings" : [true , false , null ] , "width" : 4 }"#
    try validStrings(json: json.replacingOccurrences(of: " ", with: space))
    for invalid in ["1 2", "true false", "1e999", "nullx", "0\u{000b}"] {
      let bytes = Data("{\"samples\":[\(invalid)\(space)]}".utf8)
      #expect(throws: (any Error).self) { try ExchangeJSON.validate(bytes) }
    }
  }

  @Test("UTF-8, byte and depth limits remain enforced")
  func limits() throws {
    let valid = Data(#"{"x":1}"#.utf8)
    #expect(throws: (any Error).self) { try ExchangeJSON.validate(valid, maximumBytes: valid.count - 1) }
    #expect(throws: (any Error).self) { try ExchangeJSON.validate(Data([0xef, 0xbb, 0xbf]) + valid) }
    #expect(throws: (any Error).self) { try ExchangeJSON.validate(Data([123, 34, 0xff, 34, 58, 49, 125])) }
    let deep = "{\"x\":" + String(repeating: "[", count: 64) + "0" + String(repeating: "]", count: 64) + "}"
    #expect(throws: (any Error).self) { try ExchangeJSON.validate(Data(deep.utf8)) }
  }
}
