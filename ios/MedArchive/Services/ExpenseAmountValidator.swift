import Foundation

nonisolated struct ExpenseAmountValidationResult: Equatable, Sendable {
    enum Field: Sendable { case total, selfPay, insurance }
    var blockingField: Field = .total
    var blockingMessage: String?
    var differenceHint: String?
    var totalCents: Int?
    var selfPayCents: Int?
    var insuranceCents: Int?
}

nonisolated enum ExpenseAmountValidator {
    static let maximumCents = 100_000_000_000

    static func validate(total: String, selfPay: String, insurance: String) -> ExpenseAmountValidationResult {
        let totalTrimmed = total.trimmingCharacters(in: .whitespacesAndNewlines)
        let selfPayTrimmed = selfPay.trimmingCharacters(in: .whitespacesAndNewlines)
        let insuranceTrimmed = insurance.trimmingCharacters(in: .whitespacesAndNewlines)

        let totalCents = totalTrimmed.isEmpty ? nil : parseCents(total)
        let selfPayCents = selfPayTrimmed.isEmpty ? nil : parseCents(selfPay)
        let insuranceCents = insuranceTrimmed.isEmpty ? nil : parseCents(insurance)

        var result = ExpenseAmountValidationResult(
            blockingMessage: nil,
            differenceHint: nil,
            totalCents: totalCents,
            selfPayCents: selfPayCents,
            insuranceCents: insuranceCents
        )

        if totalTrimmed.isEmpty {
            result.blockingMessage = "请填写总费用"
            return result
        }
        guard let totalCents else {
            result.blockingMessage = "总费用格式不正确（请填非负金额）"
            return result
        }
        if !selfPayTrimmed.isEmpty, selfPayCents == nil {
            result.blockingField = .selfPay
            result.blockingMessage = "个人自付金额格式不正确"
            return result
        }
        if !insuranceTrimmed.isEmpty, insuranceCents == nil {
            result.blockingField = .insurance
            result.blockingMessage = "医保支付金额格式不正确"
            return result
        }

        return validateCents(total: totalCents, selfPay: selfPayCents, insurance: insuranceCents)
    }

    // 复用已确认的旧字段补全一笔费用时，也必须检查最终一起落库的三个值。
    static func validateCents(total totalCents: Int, selfPay selfPayCents: Int?, insurance insuranceCents: Int?) -> ExpenseAmountValidationResult {
        var result = ExpenseAmountValidationResult(
            totalCents: totalCents, selfPayCents: selfPayCents, insuranceCents: insuranceCents
        )
        let selfPay = selfPayCents ?? 0
        let insurance = insuranceCents ?? 0
        guard (0...maximumCents).contains(totalCents), selfPay >= 0, insurance >= 0 else {
            result.blockingMessage = "费用金额超出范围"
            return result
        }

        if insurance > totalCents {
            result.blockingField = .insurance
            result.blockingMessage = "医保支付（¥\(yuanString(fromCents: insurance))）不能超过总费用（¥\(yuanString(fromCents: totalCents))）"
            return result
        }
        if selfPay > totalCents {
            result.blockingField = .selfPay
            result.blockingMessage = "个人自付（¥\(yuanString(fromCents: selfPay))）不能超过总费用（¥\(yuanString(fromCents: totalCents))）"
            return result
        }

        let sum = selfPay + insurance
        if sum > totalCents {
            result.blockingField = .insurance
            result.blockingMessage = "医保支付与个人自付合计（¥\(yuanString(fromCents: sum))）超过总费用（¥\(yuanString(fromCents: totalCents))）"
            return result
        }

        if sum < totalCents, selfPayCents != nil || insuranceCents != nil {
            let difference = totalCents - sum
            result.differenceHint = "自付与医保合计 ¥\(yuanString(fromCents: sum))，差额 ¥\(yuanString(fromCents: difference)) 未计入（如有其它支付方式可直接保存）"
        }
        return result
    }

    static func yuanString(fromCents cents: Int) -> String {
        let sign = cents < 0 ? "-" : ""
        let magnitude = cents.magnitude
        let yuan = magnitude / 100
        let remainder = magnitude % 100
        if remainder == 0 { return "\(sign)\(yuan)" }
        if remainder % 10 == 0 { return "\(sign)\(yuan).\(remainder / 10)" }
        let fraction = remainder < 10 ? "0\(remainder)" : "\(remainder)"
        return "\(sign)\(yuan).\(fraction)"
    }

    private static func parseCents(_ raw: String) -> Int? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }

        let integerPart = parts[0]
        var wholeDigits = ""
        if integerPart.contains(",") {
            let groups = integerPart.split(separator: ",", omittingEmptySubsequences: false)
            guard groups.count >= 2, (1...3).contains(groups[0].count), isASCIIDigits(groups[0]) else { return nil }
            wholeDigits = String(groups[0])
            for group in groups.dropFirst() {
                guard group.count == 3, isASCIIDigits(group) else { return nil }
                wholeDigits += group
            }
        } else {
            guard isASCIIDigits(integerPart) else { return nil }
            wholeDigits = String(integerPart)
        }

        var fractionCents = 0
        if parts.count == 2 {
            let fraction = parts[1]
            guard (1...4).contains(fraction.count), isASCIIDigits(fraction) else { return nil }
            for (index, char) in fraction.enumerated() {
                if index == 0 {
                    fractionCents += digitValue(char) * 10
                } else if index == 1 {
                    fractionCents += digitValue(char)
                } else if index == 2, char >= "5" {
                    fractionCents += 1
                }
            }
        }

        guard let whole = Int(wholeDigits) else { return nil }
        let (wholeCents, multiplyOverflow) = whole.multipliedReportingOverflow(by: 100)
        guard !multiplyOverflow else { return nil }
        let (totalCents, addOverflow) = wholeCents.addingReportingOverflow(fractionCents)
        guard !addOverflow, totalCents <= maximumCents else { return nil }
        return totalCents
    }

    private static func isASCIIDigits(_ substring: Substring) -> Bool {
        !substring.isEmpty && substring.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    private static func digitValue(_ char: Character) -> Int {
        Int(String(char)) ?? 0
    }
}
