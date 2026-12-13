package com.cdcloud.medarchive.data

import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import java.util.UUID

@Entity(tableName = "members")
data class MemberEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val displayName: String,
    val birthYear: Int? = null,
    val notes: String? = null,
    val isDemo: Boolean = false,
    val createdAt: Long = System.currentTimeMillis()
)

@Entity(tableName = "encounters", indices = [Index("memberId")])
data class EncounterEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val memberId: String,
    val encounterDate: Long? = null,
    val hospital: String? = null,
    val department: String? = null,
    val encounterType: String = "outpatient",
    val diagnosisText: String? = null,
    val summaryText: String? = null,
    val sourceType: String = "manual",
    val createdAt: Long = System.currentTimeMillis()
)

@Entity(tableName = "documents", indices = [Index("memberId"), Index("encounterId"), Index(value = ["sha256"], unique = true)])
data class DocumentEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val memberId: String? = null,
    val encounterId: String? = null,
    val title: String,
    val documentType: String? = null,
    val userPickedType: Boolean = false,
    val documentDate: Long? = null,
    val hospital: String? = null,
    val storedFileName: String,
    val originalFilename: String,
    val mimeType: String,
    val sha256: String,
    val ocrText: String? = null,
    val ocrEngine: String = "none",
    val isReady: Boolean = false,
    val recognitionError: String? = null,
    val candidatesJson: String? = null,
    val confirmedIndices: List<Int> = emptyList(),
    val rejectedIndices: List<Int> = emptyList(),
    val createdAt: Long = System.currentTimeMillis()
)

@Entity(tableName = "indicators", indices = [Index(value = ["canonicalName"], unique = true)])
data class IndicatorEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val categoryName: String,
    val canonicalName: String,
    val aliases: List<String> = emptyList(),
    val commonUnits: List<String> = emptyList(),
    val loinc: String? = null,
    val isActive: Boolean = true
)

@Entity(tableName = "observations", indices = [Index("memberId"), Index("indicatorId"), Index("encounterId"), Index("documentId")])
data class ObservationEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val memberId: String,
    val encounterId: String? = null,
    val indicatorId: String,
    val documentId: String? = null,
    val observedAt: Long,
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

@Entity(tableName = "expenses", indices = [Index("encounterId"), Index("documentId")])
data class ExpenseEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val memberId: String? = null,
    val encounterId: String? = null,
    val documentId: String? = null,
    val expenseDate: Long? = null,
    val totalAmountCents: Long? = null,
    val selfPayAmountCents: Long? = null,
    val insurancePaidAmountCents: Long? = null,
    val reimbursedAmountCents: Long? = null,
    val reimbursementStatus: String = "not_required",
    val notes: String? = null,
    val sourceType: String = "manual",
    val isConfirmed: Boolean = true
)

@Entity(tableName = "medications", indices = [Index("memberId"), Index("encounterId"), Index("documentId")])
data class MedicationEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val memberId: String,
    val encounterId: String? = null,
    val documentId: String? = null,
    val drugName: String,
    val dosage: String? = null,
    val frequency: String? = null,
    val durationText: String? = null,
    val startDate: Long? = null,
    val isActive: Boolean = true,
    val notes: String? = null,
    val sourceSnippet: String? = null,
    val sourceType: String = "manual",
    val isConfirmed: Boolean = true
)

@Entity(tableName = "conditions", indices = [Index(value = ["name"], unique = true)])
data class ConditionEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val name: String,
    val aliases: List<String> = emptyList(),
    val isActive: Boolean = true,
    val encounterIds: List<String> = emptyList(),
    val documentIds: List<String> = emptyList()
)
