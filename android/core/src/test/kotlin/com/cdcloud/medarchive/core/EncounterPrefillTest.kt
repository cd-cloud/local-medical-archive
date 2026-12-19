package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.model.EncounterPrefill
import com.cdcloud.medarchive.core.model.EncounterPrefillInput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

class EncounterPrefillTest {
    private val ref: LocalDate = LocalDate.of(2026, 12, 19)

    private fun input(
        dateISO: String? = null, hospital: String? = null, kindRaw: String? = null, ocr: String? = null,
        candDates: List<String> = emptyList(), candHospitals: List<String> = emptyList(), candKinds: List<String> = emptyList()
    ) = EncounterPrefillInput(
        documentDateISO = dateISO, hospitalField = hospital, kindRaw = kindRaw, ocrText = ocr,
        candidateDatesISO = candDates, candidateHospitals = candHospitals, candidateKindRaws = candKinds
    )

    @Test
    fun fillsOnlyConfidentOcrValuesNeverGuesses() {
        val ok = EncounterPrefill.make(
            listOf(input(candDates = listOf("2026-12-12"), candHospitals = listOf("市第一医院"), candKinds = listOf("lab_report"))),
            ref
        )
        assertEquals("2026-12-12", java.time.Instant.ofEpochMilli(ok.dateUtcMillis!!).atZone(java.time.ZoneOffset.UTC).toLocalDate().toString())
        assertTrue(ok.hasConfidentDate)
        assertEquals("市第一医院", ok.hospital)
        assertEquals("exam", ok.kindRaw)

        val same = EncounterPrefill.make(
            listOf(
                input(candDates = listOf("2026-12-12"), candHospitals = listOf("市第一医院"), candKinds = listOf("lab_report")),
                input(candDates = listOf("2026-12-12"), candHospitals = listOf("市第一医院"), candKinds = listOf("imaging_report"))
            ),
            ref
        )
        assertTrue(same.dateUtcMillis != null)
        assertEquals("市第一医院", same.hospital)
        assertEquals("exam", same.kindRaw)

        val diffHosp = EncounterPrefill.make(
            listOf(
                input(candDates = listOf("2026-12-12"), candHospitals = listOf("市第一医院")),
                input(candDates = listOf("2026-12-12"), candHospitals = listOf("中医院"))
            ),
            ref
        )
        assertNull("医院冲突不得任选一个乱填", diffHosp.hospital)
        assertTrue("医院冲突不影响无冲突的日期预填", diffHosp.dateUtcMillis != null)
        assertNull(diffHosp.kindRaw)

        val diffDates = EncounterPrefill.make(
            listOf(
                input(candDates = listOf("2026-12-12"), candHospitals = listOf("市第一医院")),
                input(candDates = listOf("2026-11-05"), candHospitals = listOf("市第一医院"))
            ),
            ref
        )
        assertNull("日期冲突不预填也不拿今天兜底", diffDates.dateUtcMillis)
        assertFalse(diffDates.hasConfidentDate)
        assertEquals("市第一医院", diffDates.hospital)

        val multiDatesOneDoc = EncounterPrefill.make(
            listOf(input(candDates = listOf("2026-12-12", "2026-12-10"), candHospitals = listOf("市第一医院"))),
            ref
        )
        assertNull("同一张单据多个不同日期候选属歧义，不预填", multiDatesOneDoc.dateUtcMillis)

        val empty = EncounterPrefill.make(listOf(input()), ref)
        assertNull(empty.dateUtcMillis)
        assertNull(empty.hospital)
        assertNull(empty.kindRaw)
        assertTrue(empty.isEmpty)
    }

    @Test
    fun rejectsGarbageHospitalsImplausibleDatesAndAppliesTypeRules() {
        for (badHosp in listOf("医院", "未知医院", "不详", "结果", "12", "AB")) {
            assertNull("无机构后缀或过短的医院候选不得预填：$badHosp", EncounterPrefill.make(listOf(input(candHospitals = listOf(badHosp))), ref).hospital)
        }
        for (badDate in listOf("1899-05-01", "2099-01-01", "2027-05-01", "not-a-date", "2026-13-40", "2026-02-30")) {
            assertNull("超出合理范围的日期不得预填：$badDate", EncounterPrefill.make(listOf(input(candDates = listOf(badDate))), ref).dateUtcMillis)
        }

        assertEquals("协和", EncounterPrefill.make(listOf(input(hospital = "协和")), ref).hospital)

        val checkupByHospital = EncounterPrefill.make(
            listOf(input(hospital = "美年大健康体检中心", candKinds = listOf("lab_report"))),
            ref
        )
        assertEquals("checkup", checkupByHospital.kindRaw)
        assertEquals("美年大健康体检中心", checkupByHospital.hospital)

        val checkupByOcr = EncounterPrefill.make(
            listOf(input(ocr = "某某机构\n健康体检报告\n姓名：张三", candKinds = listOf("lab_report"))),
            ref
        )
        assertEquals("checkup", checkupByOcr.kindRaw)

        val mixedVisitAndLab = EncounterPrefill.make(
            listOf(input(candKinds = listOf("outpatient_record")), input(candKinds = listOf("lab_report")), input(candKinds = listOf("prescription"))),
            ref
        )
        assertEquals("outpatient", mixedVisitAndLab.kindRaw)

        assertEquals("emergency", EncounterPrefill.make(listOf(input(candKinds = listOf("emergency_record"))), ref).kindRaw)
        assertEquals("inpatient", EncounterPrefill.make(listOf(input(candKinds = listOf("discharge_summary"))), ref).kindRaw)
        assertNull(EncounterPrefill.make(listOf(input(candKinds = listOf("invoice"))), ref).kindRaw)
    }
}
