import Foundation
import Testing
@testable import MedArchive

/// 跨端解析一致性契约测试：Swift `MedicalTextParser` + `ObservationAbnormality` 必须与 Python 端在
/// `shared/parser_cases.json` 的同一批中文医疗 OCR 样本上产出完全一致的核心字段。
struct CrossPlatformParserParityTests {
    private struct CaseFile: Decodable {
        let cases: [Case]
    }
    private struct Case: Decodable {
        struct Expense: Decodable {
            let total_yuan: String
            let self_pay_yuan: String?
            let insurance_paid_yuan: String?
        }
        struct Obs: Decodable {
            let name: String
            let value_numeric: Double?
            let value_text: String?
            let unit: String?
            let reference_low: Double?
            let reference_high: Double?
            let is_abnormal: Bool
        }
        let id: String
        let text: String
        let expected_document_type: String?
        let expected_date: String?
        let expected_hospital: String?
        let expected_expense: Expense?
        let expected_conditions: [String]
        let expected_observations: [Obs]
    }

    private final class ParityBundleToken {}

    private static func loadCases() throws -> [Case] {
        let testBundle = Bundle(for: ParityBundleToken.self)
        let url = try #require(
            testBundle.url(forResource: "parser_cases", withExtension: "json")
                ?? Bundle.main.url(forResource: "parser_cases", withExtension: "json"),
            "parser_cases.json 必须由 sync_shared_resources.sh 同步并随测试 Bundle 打包"
        )
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(CaseFile.self, from: data).cases
    }

    @Test func swiftParserMatchesSharedCrossPlatformContract() throws {
        let cases = try Self.loadCases()
        #expect(cases.count >= 5)
        let parser = MedicalTextParser()
        for c in cases {
            let parsed = parser.parse(text: c.text)
            let docType = parsed.first { $0.kind == .documentType }?.documentType
            let date = parsed.first { $0.kind == .date }?.dateString
            let hospital = parsed.first { $0.kind == .hospital }?.hospital
            #expect(docType == c.expected_document_type, "\(c.id) document_type")
            #expect(date == c.expected_date, "\(c.id) date")
            #expect(hospital == c.expected_hospital, "\(c.id) hospital")

            let exp = parsed.first { $0.kind == .expense }
            if let expected = c.expected_expense {
                // 跨端金额按分做数值等价比较：Swift Decimal 加总会省略末尾 .00("300")，Python 保留两位小数("300.00")，入库分精度一致
                #expect(MoneyParser.toCents(exp?.amountYuan) == MoneyParser.toCents(expected.total_yuan), "\(c.id) total_yuan")
                #expect(MoneyParser.toCents(exp?.selfPayYuan) == MoneyParser.toCents(expected.self_pay_yuan), "\(c.id) self_pay_yuan")
                #expect(MoneyParser.toCents(exp?.insurancePaidYuan) == MoneyParser.toCents(expected.insurance_paid_yuan), "\(c.id) insurance_paid_yuan")
            } else {
                #expect(exp == nil, "\(c.id) expense should be nil")
            }

            let conditions = parsed.filter { $0.kind == .conditionLink }.compactMap(\.name)
            #expect(conditions == c.expected_conditions, "\(c.id) conditions")

            let obs = parsed.filter { $0.kind == .observation }
            #expect(obs.count == c.expected_observations.count, "\(c.id) observation count")
            for (actual, expected) in zip(obs, c.expected_observations) {
                #expect(actual.name == expected.name, "\(c.id) obs name")
                #expect(actual.valueNumeric == expected.value_numeric, "\(c.id) \(expected.name) numeric")
                #expect(actual.valueText == expected.value_text, "\(c.id) \(expected.name) text")
                #expect(actual.unit == expected.unit, "\(c.id) \(expected.name) unit")
                #expect(actual.referenceLow == expected.reference_low, "\(c.id) \(expected.name) low")
                #expect(actual.referenceHigh == expected.reference_high, "\(c.id) \(expected.name) high")
                #expect(ObservationAbnormality.isAbnormal(actual) == expected.is_abnormal, "\(c.id) \(expected.name) abnormal")
            }
        }
    }
}
