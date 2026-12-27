import XCTest
@testable import mlx

func runCode(_ src: String) throws -> [String] {
    let vm = VM()
    var out: [String] = []
    vm.onPrint = { out.append($0) }
    try vm.run(try Parser.parse(src, file: "test.mlx"))
    return out
}

final class LanguageTests: XCTestCase {
    func check(_ src: String, _ want: String..., line: UInt = #line) {
        do { XCTAssertEqual(try runCode(src), want, line: line) } catch { XCTFail("\(error)", line: line) }
    }
    func fails(_ src: String, _ part: String, line: UInt = #line) {
        XCTAssertThrowsError(try runCode(src), line: line) { XCTAssertTrue("\($0)".contains(part), "\($0)", line: line) }
    }

    func testValuesAndOperators() {
        check("print(1 + 2 * 3, 7 % 3, -7 % 3, 2 ** 3 ** 2, 0x1F, 1_000, 1.5e3)", "7 1 2 512 31 1000 1500")
        check("print(1 / 2, 10 / 5, \"a\" + 1, [1] + [2], !true, not false)", "0.5 2 a1 [1, 2] false true")
        check("print(1 < 2 && 2 < 1, null ?? 5, 0 ?? 5, 0 || 6, true ? 1 : 2)", "false 5 0 6 1")
        check("print([1, {a: 2}] == [1, {a: 2}], 1 == \"1\", 2 in [1, 2], \"k\" in {k: 1}, \"el\" in \"hello\")", "true false true true true")
        check("print(1..4, 1..=4, [...1..3, 9])", "[1, 2, 3] [1, 2, 3, 4] [1, 2, 9]")
        check("print(-2 ** 2, (1 +\n 2))", "-4 3")
    }
    func testStrings() {
        check(#"let n = "Bo"; print("Hi ${n}! ${1 + 1} ${"in ${n}"} ${ {a: 1}.a } \$x \u{41}")"#, "Hi Bo! 2 in Bo 1 $x A")
        check("print(`raw ${x} \\n`)", "raw ${x} \\n")
        check("print(\"\"\"\na\n\"b\" \"\"\")", "a\n\"b\" ")
        check(#"print("a,b".split(","), "Hello".slice(1, 3), "Hello".slice(-2), "x".repeat(3), "7".padStart(3, "0"), "abc".indexOf("c"), "héllo".length)"#, #"["a", "b"] el lo xxx 007 2 5"#)
        check(#"print("a1b22".matches("[a-z](\\d+)"), num("3.5"), num("zz", 9), "Ab".lower())"#, #"[["a1", "1"], ["b22", "22"]] 3.5 9 ab"#)
    }
    func testScopesAndClosures() {
        check("fn counter() { var n = 0; return fn() { n += 1; return n } }\nlet a = counter()\na()\nprint(a(), counter()())", "2 1")
        check("var fs = []\nfor i in 0..3 { fs.push(fn() => i) }\nprint(fs.map(fn(f) => f()))", "[0, 1, 2]")
        check("print(later(2))\nfn later(x) { return x * k() }\nfn k() => 21", "42")
        check("let x = 1\nif true { let x = x + 1; print(x) }\nprint(x)", "2", "1")
        check("fn f(a, b = a * 2, c = 0) => [a, b, c]\nprint(f(1), f(1, 5), f(1, c: 9))", "[1, 2, 0] [1, 5, 0] [1, 2, 9]")
        check("fn fib(n) { if n < 2 { return n } return fib(n - 1) + fib(n - 2) }".replacingOccurrences(of: "} return", with: "}\nreturn") + "\nprint(fib(15))", "610")
    }
    func testControlFlow() {
        check("var i = 0\nwhile true { i += 1; if i == 2 { continue }; if i > 4 { break }; print(i) }", "1", "3", "4")
        check("for i, v in [\"a\", \"b\"] { print(i, v) }\nfor k, v in {x: 1} { print(k, v) }\nfor k in {y: 1} { print(k) }\nfor c in \"hi\" { print(c) }", "0 a", "1 b", "x 1", "y", "h", "i")
        check("fn g(x) => match x { 1, 2 => \"low\", 3..=5 => \"mid\", \"s\" => \"text\", _ if x > 100 => \"huge\", _ => \"other\" }\nprint(g(2), g(5), g(\"s\"), g(101), g(50))", "low mid text huge other")
        check("match 3 {\n  3 => { print(\"yes\") }\n  _ => { print(\"no\") }\n}", "yes")
        check("fn f() { try { return 1 } finally { print(\"fin\") } }\nprint(f())", "fin", "1")
    }
    func testErrors() {
        check("try { throw \"boom\" } catch e { print(e.message, e.line) }", "boom 1")
        check("try { throw error(\"no\", \"MyError\") } catch e { print(e.kind) }", "MyError")
        check("try { null.x } catch e { print(e.kind) }\nlet m = null\nprint(m?.a, m?.go())", "NullError", "null null")
        fails("let a = 1\na = 2", "cannot change")
        fails("print(nope)", "Unknown name 'nope'")
        fails("fn f() { f() }\nf()", "StackOverflow")
        fails("http.get(\"x\")", "Add 'use http'")
        fails("use http\nhttp.gte(\"x\")", "has no 'gte'")
        fails("use nothing", "no API called")
        fails("let s = \"abc", "never closed")
        fails("let f = fn(a) => a\nf(b: 1)", "no parameter called 'b'")
        fails("if true { print(1)", "never closed")
        fails(String(repeating: "(", count: 5000), "nested too deeply")
        fails("return 1", "inside a function")
        fails("print(1) print(2)", "new line")
    }
    func testCollections() {
        check("let l = [3, 1, 2]\nl.push(0)\nprint(l.sort(), l.sort(fn(a, b) => b - a), l.sort(fn(x) => -x), l, l[-1], l[99], l.sum(), l.max())", "[0, 1, 2, 3] [3, 2, 1, 0] [3, 2, 1, 0] [3, 1, 2, 0] 0 null 6 3")
        check("print([1, 2, 3].map(fn(x) => x * 2).filter(fn(x) => x > 2).reduce(fn(a, b) => a + b, 0))", "10")
        check("let m = {b: 1, \"a c\": 2, [\"z\" + 1]: 3}\nm.b += 1\nm[\"q\"] = 4\nm.delete(\"z1\")\nprint(m, m.keys(), m.has(\"b\"), m.get(\"no\", 7), {...m, b: 0}.b)", #"{b: 2, a c: 2, q: 4} ["b", "a c", "q"] true 7 0"#)
        check("let a = 1; let o = {a, b: 2}; print(o)", "{a: 1, b: 2}")
        check("let a = [1]\na.push(a)\nprint(len(a), a == a)\nprint(a.length)", "2 true", "2")
    }
    func testTypes() {
        check("""
        type Shape { name = "shape"
          fn label() => self.name + " " + self.area()
          fn area() => 0 }
        type Square : Shape { side
          fn area() => self.side ** 2 }
        let s = Square(name: "sq", side: 3)
        print(s.label(), s is Square, s is Shape, typeof(s), s is "Square")
        type P { x, y; fn init(v) { self.x = v; self.y = v } }
        print(P(4))
        """, "sq 9 true true Square true", "P {x: 4, y: 4}")
    }
    func testBuiltins() {
        check(#"print(json.parse("{\"a\":[1,true,null,\"\\u0041\\ud83d\\ude00\"]}"), json.stringify({b: 1, a: [1.5]}))"#, #"{a: [1, true, null, "A😀"]} {"a":[1.5],"b":1}"#)
        check("print(math.floor(2.7), math.max(1, 5, 3), math.pi > 3, (2.567).round(2), (2).fixed(2))", "2 5 true 2.57 2.00")
        check(#"print(codec.sha256("abc"), codec.unbase64(codec.base64("hé")), codec.url("a b&c"))"#, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad hé a%20b%26c")
        check("3 |> print\n[1, 2] |> len() |> print", "3", "2")
        check("print(1 / 0, (0/0).floor(), \"x\".repeat(-1), [1, 2, 3].slice(2, 1), \"abc\"[1e300])", "inf nan  [] null")
        fails("json.parse(\"{\")", "ParseError")
    }
    func testRunawayCodeCanBeStopped() throws {
        let vm = VM(), done = expectation(description: "stopped")
        let p = try Parser.parse("while true { try { while true {} } catch { } }", file: "loop")
        Thread {
            do { try vm.run(p); XCTFail("should have been stopped") } catch { XCTAssertTrue((error as? MLXError)?.isKill ?? false) }
            done.fulfill()
        }.start()
        Thread.sleep(forTimeInterval: 0.1)
        vm.stop()
        wait(for: [done], timeout: 5)
    }
    func testSpeed() throws {
        let t = Date()
        _ = try runCode("var n = 0\nfor i in 0..1000000 { n += i % 7 }\nprint(n)")
        print("1M loop steps: \(Date().timeIntervalSince(t)) s")
    }
}
