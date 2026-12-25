package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.parser.MedicalTextParser
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.math.BigDecimal

class ParserContractTest {
    private val json = Json { ignoreUnknownKeys = true }
    @Serializable
    data class ExpectedObs(
        val name: String,
        val value_numeric: Double? = null,
        val value_text: String? = null,
        val unit: String? = null,
        val reference_low: Double? = null,
        val reference_high: Double? = null,
        val is_abnormal: Boolean = false
    )

    @Serializable
    data class ExpectedExpense(val total_yuan: String? = null, val self_pay_yuan: String? = null, val insurance_paid_yuan: String? = null)

    @Serializable
    data class ContractCase(
        val id: String,
        val text: String,
        val expected_document_type: String? = null,
        val expected_date: String? = null,
        val expected_hospital: String? = null,
        val expected_expense: ExpectedExpense? = null,
        val expected_conditions: List<String> = emptyList(),
        val expected_observations: List<ExpectedObs> = emptyList()
    )

    @Serializable
    data class ContractFile(val cases: List<ContractCase>)

    @Test
    fun sharedParserCasesMatchSwiftAndPythonContract() {
        val file = listOf(File("../shared/parser_cases.json"), File("../../shared/parser_cases.json"), File("shared/parser_cases.json"))
            .firstOrNull { it.exists() } ?: error("shared/parser_cases.json not found")
        val contract = json.decodeFromString<ContractFile>(file.readText())
        assertTrue("契约样本不能为空", contract.cases.isNotEmpty())
        val parser = MedicalTextParser()

        for (c in contract.cases) {
            val result = parser.parse(c.text)
            val type = result.firstOrNull { it.kind == CandidateKind.DOCUMENT_TYPE }?.documentType
            val date = result.firstOrNull { it.kind == CandidateKind.DATE }?.dateString
            val hospital = result.firstOrNull { it.kind == CandidateKind.HOSPITAL }?.hospital
            val expense = result.firstOrNull { it.kind == CandidateKind.EXPENSE }
            val conditions = result.filter { it.kind == CandidateKind.CONDITION_LINK }.mapNotNull { it.name }
            val obs = result.filter { it.kind == CandidateKind.OBSERVATION }

            assertEquals("[${c.id}] document_type", c.expected_document_type, type)
            assertEquals("[${c.id}] date", c.expected_date, date)
            assertEquals("[${c.id}] hospital", c.expected_hospital, hospital)

            if (c.expected_expense == null) {
                assertEquals("[${c.id}] expense should be null", null, expense)
            } else {
                assertTrue("[${c.id}] expense missing", expense != null)
                fun cents(s: String?): Long? = s?.let { (BigDecimal(it) * BigDecimal(100)).toLong() }
                assertEquals("[${c.id}] total_yuan", cents(c.expected_expense.total_yuan), cents(expense!!.amountYuan))
                assertEquals("[${c.id}] self_pay_yuan", cents(c.expected_expense.self_pay_yuan), cents(expense.selfPayYuan))
                assertEquals("[${c.id}] insurance_paid_yuan", cents(c.expected_expense.insurance_paid_yuan), cents(expense.insurancePaidYuan))
            }

            assertEquals("[${c.id}] conditions", c.expected_conditions, conditions)
            assertEquals("[${c.id}] observation count: got ${obs.map { "${it.name}=${it.valueNumeric ?: it.valueText}" }}",
                c.expected_observations.size, obs.size)
            for ((idx, exp) in c.expected_observations.withIndex()) {
                val got = obs[idx]
                assertEquals("[${c.id}] obs[$idx] name", exp.name, got.name)
                assertEquals("[${c.id}] obs[$idx] value_numeric", exp.value_numeric, got.valueNumeric)
                assertEquals("[${c.id}] obs[$idx] value_text", exp.value_text, got.valueText)
                assertEquals("[${c.id}] obs[$idx] unit", exp.unit, got.unit)
                assertEquals("[${c.id}] obs[$idx] reference_low", exp.reference_low, got.referenceLow)
                assertEquals("[${c.id}] obs[$idx] reference_high", exp.reference_high, got.referenceHigh)
                val abnormal = ObservationAbnormality.isAbnormal(got.valueNumeric, got.valueText, got.referenceLow, got.referenceHigh, got.flag)
                assertEquals("[${c.id}] obs[$idx] is_abnormal", exp.is_abnormal, abnormal)
            }
        }
        println("Android :core passed ${contract.cases.size} shared parser contract cases")
    }

    @Test
    fun urineGluedQualitativeAndUnitlessCatalogNumbersAreExtracted() {
        val text = "社区医院尿常规检验报告\n报告日期:2026-04-19\n尿蛋白阴性\n尿糖阴性\n酸碱度6.0"
        val obs = MedicalTextParser().parse(text).filter { it.kind == CandidateKind.OBSERVATION }
        assertEquals(3, obs.size)
        assertEquals("尿蛋白", obs[0].name)
        assertEquals("阴性", obs[0].valueText)
        assertFalse(ObservationAbnormality.isAbnormal(obs[0].valueNumeric, obs[0].valueText, obs[0].referenceLow, obs[0].referenceHigh, obs[0].flag))
        assertEquals("尿葡萄糖", obs[1].name)
        assertEquals("阴性", obs[1].valueText)
        assertEquals("尿酸碱度", obs[2].name)
        assertEquals(6.0, obs[2].valueNumeric)
        assertEquals(null, obs[2].unit)

        val pos = MedicalTextParser().parse("某医院检验报告\n尿潜血阳性\n尿比重1.015").filter { it.kind == CandidateKind.OBSERVATION }
        assertTrue(pos.any { it.name == "尿潜血" && it.valueText == "阳性" && ObservationAbnormality.isAbnormal(it.valueNumeric, it.valueText, it.referenceLow, it.referenceHigh, it.flag) })
        assertTrue(pos.any { it.name == "尿比重" && it.valueNumeric == 1.015 })

        val nonCatalog = MedicalTextParser().parse("门诊病历\n常规体检结果阴性").filter { it.kind == CandidateKind.OBSERVATION && it.name == "常规体检结果" }
        assertTrue(nonCatalog.isEmpty())
    }
}
