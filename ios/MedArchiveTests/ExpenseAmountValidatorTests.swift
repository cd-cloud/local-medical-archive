import Foundation
import Testing
@testable import MedArchive

struct ExpenseAmountValidatorTests {
    @Test func visitExpensesAreOptionalButUseTheSameLimits() {
        #expect(ManualEncounterExtras().validationError() == nil)
        #expect(ManualEncounterExtras(insuranceYuan: "10").validate().totalError != nil)
        for (own, insurance) in [("0", "120"), ("60", "60"), ("120", ""), ("20", "80"), ("5", "10")] {
            let extras = ManualEncounterExtras(totalYuan: "100", selfPayYuan: own, insuranceYuan: insurance)
            let amounts = ExpenseAmountValidator.validate(total: "100", selfPay: own, insurance: insurance)
            #expect(extras.validationError() == amounts.blockingMessage)
        }
    }

    @Test func insuranceExceedingTotalBlocksAndNamesInsurance() {
        let result = ExpenseAmountValidator.validate(total: "100", selfPay: "0.00", insurance: "120")
        #expect(result.blockingMessage != nil)
        #expect(result.blockingMessage?.contains("医保支付") == true)
        #expect(result.blockingMessage?.contains("总费用") == true)
        #expect(result.differenceHint == nil)
        #expect(result.totalCents == 10000)
        #expect(result.selfPayCents == 0)
        #expect(result.insuranceCents == 12000)

        let emptySelf = ExpenseAmountValidator.validate(total: "100", selfPay: "", insurance: "120")
        #expect(emptySelf.blockingMessage != nil)
        #expect(emptySelf.blockingMessage?.contains("医保支付") == true)
        #expect(emptySelf.selfPayCents == nil)
    }

    @Test func selfPayExceedingTotalBlocksAndNamesSelfPay() {
        let result = ExpenseAmountValidator.validate(total: "100", selfPay: "120", insurance: "")
        #expect(result.blockingMessage != nil)
        #expect(result.blockingMessage?.contains("个人自付") == true)
        #expect(result.blockingMessage?.contains("总费用") == true)
        #expect(result.differenceHint == nil)
        #expect(result.selfPayCents == 12000)
        #expect(result.insuranceCents == nil)
    }

    @Test func combinedPaymentsExceedingTotalBlockWithSumMessage() {
        let result = ExpenseAmountValidator.validate(total: "100", selfPay: "80", insurance: "50")
        #expect(result.blockingMessage != nil)
        #expect(result.blockingMessage?.contains("合计") == true)
        #expect(result.blockingMessage?.contains("130") == true)
        #expect(result.differenceHint == nil)
    }

    @Test func exactFullInsuranceOrFullSelfPayCanSaveWithoutHint() {
        let fullInsurance = ExpenseAmountValidator.validate(total: "100", selfPay: "0", insurance: "100")
        #expect(fullInsurance.blockingMessage == nil)
        #expect(fullInsurance.differenceHint == nil)
        #expect(fullInsurance.selfPayCents == 0)
        #expect(fullInsurance.insuranceCents == 10000)

        let autoZeroSelf = ExpenseAmountValidator.validate(total: "100", selfPay: "0.00", insurance: "100")
        #expect(autoZeroSelf.blockingMessage == nil)
        #expect(autoZeroSelf.differenceHint == nil)

        let fullSelfPay = ExpenseAmountValidator.validate(total: "100", selfPay: "100", insurance: "")
        #expect(fullSelfPay.blockingMessage == nil)
        #expect(fullSelfPay.differenceHint == nil)
        #expect(fullSelfPay.selfPayCents == 10000)
        #expect(fullSelfPay.insuranceCents == nil)
    }

    @Test func partialInsuranceWithAutoSelfPayMatchesTotalCleanly() {
        let result = ExpenseAmountValidator.validate(total: "100", selfPay: "20.00", insurance: "80")
        #expect(result.blockingMessage == nil)
        #expect(result.differenceHint == nil)
        #expect(result.totalCents == 10000)
        #expect(result.selfPayCents == 2000)
        #expect(result.insuranceCents == 8000)
    }

    @Test func partialInsuranceWithEmptySelfPayShowsNonBlockingDifferenceHint() {
        let result = ExpenseAmountValidator.validate(total: "100", selfPay: "", insurance: "80")
        #expect(result.blockingMessage == nil)
        #expect(result.differenceHint != nil)
        #expect(result.totalCents == 10000)
        #expect(result.selfPayCents == nil)
        #expect(result.insuranceCents == 8000)
    }

    @Test func insuranceFirstThenLoweringTotalStillBlocksInsuranceOverTotal() {
        let initial = ExpenseAmountValidator.validate(total: "200", selfPay: "80.00", insurance: "120")
        #expect(initial.blockingMessage == nil)
        #expect(initial.differenceHint == nil)

        let autoSelfAfterLower = ExpenseAmountValidator.validate(total: "100", selfPay: "0.00", insurance: "120")
        #expect(autoSelfAfterLower.blockingMessage != nil)
        #expect(autoSelfAfterLower.blockingMessage?.contains("医保支付") == true)
        #expect(autoSelfAfterLower.selfPayCents == 0)
        #expect(autoSelfAfterLower.insuranceCents == 12000)
        #expect(autoSelfAfterLower.totalCents == 10000)
    }

    @Test func manualSelfPayDifferenceIsNonBlockingAndOverTotalBlocks() {
        let diff = ExpenseAmountValidator.validate(total: "100", selfPay: "70", insurance: "20")
        #expect(diff.blockingMessage == nil)
        #expect(diff.differenceHint != nil)
        #expect(diff.differenceHint?.contains("差额") == true)

        let overTotal = ExpenseAmountValidator.validate(total: "100", selfPay: "120", insurance: "0")
        #expect(overTotal.blockingMessage != nil)
        #expect(overTotal.blockingMessage?.contains("个人自付") == true)
        #expect(overTotal.differenceHint == nil)

        let manualKeptThenTotalLowered = ExpenseAmountValidator.validate(total: "100", selfPay: "150", insurance: "")
        #expect(manualKeptThenTotalLowered.blockingMessage != nil)
        #expect(manualKeptThenTotalLowered.blockingMessage?.contains("个人自付") == true)
    }

    @Test func emptyInvalidNegativeAndOverLimitAmountsBlock() {
        for raw in ["", "   ", "abc", "-5", "48,6", "12abc", "99999999999", "1.23456"] {
            let result = ExpenseAmountValidator.validate(total: raw, selfPay: "", insurance: "")
            #expect(result.blockingMessage != nil, "total=\(raw) 应阻断")
            #expect(result.totalCents == nil)
            #expect(result.differenceHint == nil)
        }
        #expect(ExpenseAmountValidator.validate(total: " ", selfPay: "1", insurance: "1").blockingMessage == "请填写总费用")

        let badSelf = ExpenseAmountValidator.validate(total: "100", selfPay: "-5", insurance: "10")
        #expect(badSelf.blockingMessage == "个人自付金额格式不正确")
        #expect(badSelf.selfPayCents == nil)

        let badInsurance = ExpenseAmountValidator.validate(total: "100", selfPay: "10", insurance: "-5")
        #expect(badInsurance.blockingMessage == "医保支付金额格式不正确")
        #expect(badInsurance.insuranceCents == nil)

        #expect(ExpenseAmountValidator.validate(total: "100", selfPay: "abc", insurance: "").blockingMessage == "个人自付金额格式不正确")
        #expect(ExpenseAmountValidator.validate(total: "100", selfPay: "", insurance: "abc").blockingMessage == "医保支付金额格式不正确")
    }

    @Test func legacyEditWithMissingOrPartialPaymentsDoesNotBlock() {
        let bothEmpty = ExpenseAmountValidator.validate(total: "100", selfPay: "", insurance: "")
        #expect(bothEmpty.blockingMessage == nil)
        #expect(bothEmpty.differenceHint == nil)
        #expect(bothEmpty.totalCents == 10000)

        let partialLegacy = ExpenseAmountValidator.validate(total: "100", selfPay: "30", insurance: "")
        #expect(partialLegacy.blockingMessage == nil)
        #expect(partialLegacy.differenceHint != nil)
    }

    @Test func moneyParserCompatibleFormatsAndLimits() {
        let grouped = ExpenseAmountValidator.validate(total: "1,280.50", selfPay: "¥1,280.50 元", insurance: "")
        #expect(grouped.blockingMessage == nil)
        #expect(grouped.totalCents == 128050)
        #expect(grouped.selfPayCents == 128050)

        #expect(ExpenseAmountValidator.validate(total: "¥ 48.60", selfPay: "", insurance: "").totalCents == 4860)
        #expect(ExpenseAmountValidator.validate(total: "120.50 元", selfPay: "", insurance: "").totalCents == 12050)
        #expect(ExpenseAmountValidator.validate(total: "12.345", selfPay: "", insurance: "").totalCents == 1235)
        #expect(ExpenseAmountValidator.validate(total: "0", selfPay: "0.00", insurance: "").totalCents == 0)

        let maxAllowed = ExpenseAmountValidator.validate(total: "1000000000", selfPay: "", insurance: "")
        #expect(maxAllowed.totalCents == ExpenseAmountValidator.maximumCents)
        #expect(maxAllowed.blockingMessage == nil)

        let aboveMax = ExpenseAmountValidator.validate(total: "1000000000.01", selfPay: "", insurance: "")
        #expect(aboveMax.totalCents == nil)
        #expect(aboveMax.blockingMessage != nil)
    }

    @Test func typicalLegalInputsUsedByUITestsRemainSaveable() {
        let withSelf = ExpenseAmountValidator.validate(total: "86.5", selfPay: "86.5", insurance: "")
        #expect(withSelf.blockingMessage == nil)
        #expect(withSelf.totalCents == 8650)

        let onlyTotal = ExpenseAmountValidator.validate(total: "86.5", selfPay: "86.50", insurance: "")
        #expect(onlyTotal.blockingMessage == nil)

        let seededFlow = ExpenseAmountValidator.validate(total: "100", selfPay: "70.00", insurance: "30")
        #expect(seededFlow.blockingMessage == nil)
        #expect(seededFlow.differenceHint == nil)
    }

    @Test func yuanStringFormatsCentsWithoutFloatTails() {
        #expect(ExpenseAmountValidator.yuanString(fromCents: 12000) == "120")
        #expect(ExpenseAmountValidator.yuanString(fromCents: 12050) == "120.5")
        #expect(ExpenseAmountValidator.yuanString(fromCents: 12005) == "120.05")
        #expect(ExpenseAmountValidator.yuanString(fromCents: 5) == "0.05")
        #expect(ExpenseAmountValidator.yuanString(fromCents: 0) == "0")
    }
}
