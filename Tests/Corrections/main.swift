import Foundation

// Parse only strings supplied by this test, leaving app preferences untouched.
let builtins = try Corrections(rules: Corrections.builtins)
precondition(builtins.apply("极致的低延尺。") == "极致的低延迟。")
precondition(builtins.apply("极致的第一延迟！") == "极致的低延迟！")
let unchanged = "第一名，第一延迟，低延时，尺子，低延迟。"
precondition(builtins.apply(unchanged) == unchanged)
let custom = try Corrections(rules: " 甲 = 乙 \r\n甲乙=丙\n乙=甲\n\n.*=星号")
precondition(custom.apply("甲乙甲乙甲") == "丙丙乙")
precondition(custom.apply("甲甲乙乙") == "乙丙甲")
precondition(custom.apply("🙂test.*") == "🙂test星号")
let disabled = try Corrections(rules: " \n")
precondition(disabled.apply("低延尺") == "低延尺")

func reject(_ input: String) {
  precondition((try? Corrections(rules: input)) == nil, "无效词表未被拒绝")
}
for bad in ["错", "错=", "=正", "错=正=正", "错=正\n 错 = 另", "错=\t正", "错=正\u{0}", "错=正\u{2028}字"] {
  reject(bad)
}
let tooLong = String(repeating: "词", count: 65)
reject(tooLong + "=正")
reject("错=" + tooLong)
reject("错=a" + String(repeating: "\u{301}", count: 512))
reject(String(repeating: " ", count: 131073))
let full = (1...200).map { "错\($0)=正\($0)" }.joined(separator: "\n")
let atLimit = try Corrections(rules: full)
precondition(atLimit.apply("错200") == "正200")
reject(full + "\n多=余")
print("纠错词表测试通过")
