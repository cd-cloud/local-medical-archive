package com.cdcloud.medarchive.core.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.UUID

enum class DocumentKind(val raw: String, val label: String, val category: String) {
    OUTPATIENT_RECORD("outpatient_record", "门诊病历", "record"),
    EMERGENCY_RECORD("emergency_record", "急诊病历", "record"),
    DISCHARGE_SUMMARY("discharge_summary", "住院/出院资料", "record"),
    PRESCRIPTION("prescription", "医嘱/处方", "record"),
    LAB_REPORT("lab_report", "检验报告", "lab"),
    IMAGING_REPORT("imaging_report", "检查/影像报告", "lab"),
    PATHOLOGY_REPORT("pathology_report", "病理报告", "lab"),
    INVOICE("invoice", "发票/费用清单", "billing"),
    REIMBURSEMENT("reimbursement", "报销材料", "billing"),
    GUIDANCE("guidance", "导引/申请单", "record"),
    OTHER("other", "其他", "other");

    companion object {
        private val byRaw = entries.associateBy { it.raw }
        fun fromRaw(raw: String?): DocumentKind? = raw?.let { byRaw[it] }
    }
}

@Serializable(with = CandidateKindSerializer::class)
enum class CandidateKind(val raw: String) {
    DOCUMENT_TYPE("document_type"),
    DATE("date"),
    HOSPITAL("hospital"),
    OBSERVATION("observation"),
    EXPENSE("expense"),
    CONDITION_LINK("condition_link"),
    MEDICATION("medication"),
    /** 桌面/旧版备份中的复查待办，仅用于兼容解码与下标重映射，不作为当前候选类型 */
    ACTION_ITEM("action_item"),
    UNKNOWN("unknown");

    companion object {
        private val byRaw = entries.associateBy { it.raw }
        fun fromRaw(raw: String): CandidateKind = byRaw[raw] ?: UNKNOWN
    }
}

object CandidateKindSerializer : kotlinx.serialization.KSerializer<CandidateKind> {
    override val descriptor = kotlinx.serialization.descriptors.PrimitiveSerialDescriptor(
        "CandidateKind", kotlinx.serialization.descriptors.PrimitiveKind.STRING
    )

    override fun deserialize(decoder: kotlinx.serialization.encoding.Decoder): CandidateKind =
        CandidateKind.fromRaw(decoder.decodeString())

    override fun serialize(encoder: kotlinx.serialization.encoding.Encoder, value: CandidateKind) {
        encoder.encodeString(value.raw)
    }
}

@Serializable
data class IndicatorSeed(
    val category: String,
    val canonical: String,
    val aliases: List<String> = emptyList(),
    val units: List<String> = emptyList(),
    val loinc: String? = null
)

@Serializable
data class ParsedCandidate(
    val id: String = UUID.randomUUID().toString(),
    val kind: CandidateKind,
    val provider: String = "rules",
    val documentType: String? = null,
    val dateString: String? = null,
    val hospital: String? = null,
    val name: String? = null,
    val rawName: String? = null,
    val valueNumeric: Double? = null,
    val valueText: String? = null,
    val unit: String? = null,
    val referenceLow: Double? = null,
    val referenceHigh: Double? = null,
    val referenceText: String? = null,
    val loinc: String? = null,
    val flag: String? = null,
    val amountYuan: String? = null,
    val selfPayYuan: String? = null,
    val insurancePaidYuan: String? = null,
    val dosage: String? = null,
    val frequency: String? = null,
    val durationText: String? = null,
    val snippet: String? = null
) {
    val observationDedupKey: String?
        get() = if (kind == CandidateKind.OBSERVATION) {
            "obs:${name ?: ""}|${valueNumeric?.toString() ?: ""}|${valueText ?: ""}|${unit ?: ""}"
        } else null
}

@Serializable
data class BackupManifest(
    val format: String,
    val createdAt: String,
    val appVersion: String,
    val encrypted: Boolean,
    val kdf: String? = null,
    val saltHex: String? = null,
    val documentsCount: Int = 0
)

@Serializable
data class MemberDTO(
    val id: String,
    val displayName: String,
    val birthYear: Int? = null,
    val notes: String? = null,
    val createdAt: String
)

@Serializable
data class EncounterDTO(
    val id: String,
    val memberId: String,
    val encounterDate: String? = null,
    val hospital: String? = null,
    val department: String? = null,
    val encounterType: String = "outpatient",
    val diagnosisText: String? = null,
    val summaryText: String? = null,
    val sourceType: String = "manual",
    val createdAt: String
)

@Serializable
data class DocumentDTO(
    val id: String,
    val memberId: String? = null,
    val encounterId: String? = null,
    val title: String,
    val documentType: String? = null,
    val documentDate: String? = null,
    val hospital: String? = null,
    val archiveFile: String,
    val originalFilename: String,
    val mimeType: String,
    val sha256: String,
    val ocrText: String? = null,
    val ocrEngine: String = "none",
    val isReady: Boolean = false,
    val candidates: List<ParsedCandidate>? = null,
    val confirmedIndices: List<Int> = emptyList(),
    val rejectedIndices: List<Int> = emptyList(),
    val createdAt: String
)

@Serializable
data class ConditionDTO(
    val id: String,
    val name: String,
    val aliases: List<String> = emptyList(),
    val isActive: Boolean = true,
    val encounterIds: List<String> = emptyList(),
    val documentIds: List<String> = emptyList()
)

@Serializable
data class IndicatorDTO(
    val id: String,
    val categoryName: String,
    val canonicalName: String,
    val aliases: List<String> = emptyList(),
    val commonUnits: List<String> = emptyList(),
    val loinc: String? = null,
    val isActive: Boolean = true
)

@Serializable
data class ObservationDTO(
    val id: String,
    val memberId: String,
    val encounterId: String? = null,
    val indicatorId: String,
    val documentId: String? = null,
    val observedAt: String,
    val valueNumeric: Double? = null,
    val valueText: String? = null,
    val unit: String? = null,
    val referenceLow: Double? = null,
    val referenceHigh: Double? = null,
    val referenceText: String? = null,
    val hospitalOrLab: String? = null,
    val sourceSnippet: String? = null,
    val sourceType: String = "manual",
    val isConfirmed: Boolean = true
)

@Serializable
data class ExpenseDTO(
    val id: String,
    val encounterId: String? = null,
    val documentId: String? = null,
    val expenseDate: String? = null,
    val totalAmountCents: Long? = null,
    val selfPayAmountCents: Long? = null,
    val insurancePaidAmountCents: Long? = null,
    val reimbursedAmountCents: Long? = null,
    val reimbursementStatus: String = "not_required",
    val notes: String? = null,
    val sourceType: String = "manual",
    val isConfirmed: Boolean = true
)

@Serializable
data class MedicationDTO(
    val id: String,
    val memberId: String,
    val encounterId: String? = null,
    val documentId: String? = null,
    val drugName: String,
    val dosage: String? = null,
    val frequency: String? = null,
    val durationText: String? = null,
    val startDate: String? = null,
    val isActive: Boolean = true,
    val notes: String? = null,
    val sourceSnippet: String? = null,
    val sourceType: String = "manual",
    val isConfirmed: Boolean = true
)

@Serializable
data class PortableBackup(
    val format: String = "lma-portable-v1",
    val createdAt: String,
    val source: String = "android",
    val members: List<MemberDTO> = emptyList(),
    val encounters: List<EncounterDTO> = emptyList(),
    val documents: List<DocumentDTO> = emptyList(),
    val conditions: List<ConditionDTO> = emptyList(),
    val indicators: List<IndicatorDTO> = emptyList(),
    val observations: List<ObservationDTO> = emptyList(),
    val expenses: List<ExpenseDTO> = emptyList(),
    val medications: List<MedicationDTO> = emptyList()
)
