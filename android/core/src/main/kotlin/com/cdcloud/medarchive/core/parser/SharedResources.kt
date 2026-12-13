package com.cdcloud.medarchive.core.parser

import com.cdcloud.medarchive.core.model.IndicatorSeed
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

@Serializable
data class SharedRulesPayload(
    @SerialName("doc_type_rules") val docTypeRules: List<RuleItem> = emptyList(),
    @SerialName("header_short_rules") val headerShortRules: List<RuleItem> = emptyList(),
    @SerialName("ocr_unit_fixes") val ocrUnitFixes: List<UnitFix> = emptyList(),
    @SerialName("noise_lab_tokens") val noiseLabTokens: List<String> = emptyList(),
    @SerialName("drug_form_suffixes") val drugFormSuffixes: List<String> = emptyList(),
    @SerialName("vital_names") val vitalNames: List<String> = emptyList(),
    @SerialName("expense_patterns") val expensePatterns: ExpensePatterns = ExpensePatterns()
) {
    @Serializable
    data class RuleItem(val type: String, val pattern: String)

    @Serializable
    data class UnitFix(val pattern: String, val replacement: String)

    @Serializable
    data class ExpensePatterns(
        @SerialName("total_primary") val totalPrimary: String? = null,
        val total: String = "",
        @SerialName("self_pay") val selfPay: String = "",
        val insurance: String = "",
        @SerialName("other_insurance") val otherInsurance: String? = null,
        @SerialName("account_pay") val accountPay: String? = null,
        @SerialName("cash_pay") val cashPay: String? = null,
        @SerialName("self_fee") val selfFee: String? = null
    )
}

object SharedResources {
    private val json = Json { ignoreUnknownKeys = true }

    private fun readText(name: String): String {
        SharedResources::class.java.classLoader?.getResourceAsStream(name)?.use {
            return it.readBytes().decodeToString()
        }
        val candidates = listOf(
            File("../shared/$name"),
            File("../../shared/$name"),
            File("shared/$name")
        )
        for (f in candidates) if (f.exists()) return f.readText()
        error("Missing shared resource: $name")
    }

    val rules: SharedRulesPayload by lazy { json.decodeFromString(readText("rules.json")) }
    val indicators: List<IndicatorSeed> by lazy { json.decodeFromString(readText("indicators.json")) }

    private val lookupIndex: Map<String, List<IndicatorSeed>> by lazy {
        val map = HashMap<String, MutableList<IndicatorSeed>>()
        for (seed in indicators) {
            for (key in listOf(seed.canonical) + seed.aliases) {
                val k = key.trim().lowercase()
                if (k.isNotEmpty()) map.getOrPut(k) { ArrayList() }.add(seed)
            }
        }
        map
    }

    fun lookupIndicators(key: String): List<IndicatorSeed> =
        lookupIndex[key.trim().lowercase()] ?: emptyList()
}
