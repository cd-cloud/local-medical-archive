package com.cdcloud.medarchive.data

import android.content.Context
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteOpenHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.backup.CalendarDates
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.time.LocalDate
import java.time.ZoneId

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AppDatabaseMigrationTest {

    @Test
    fun migration1To2ConvertsLegacyLocalMidnightDatesToUtcCalendarDates() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val dbName = "migration-test-${System.nanoTime()}.db"
        val config = SupportSQLiteOpenHelper.Configuration.builder(context)
            .name(dbName)
            .callback(object : SupportSQLiteOpenHelper.Callback(1) {
                override fun onCreate(db: SupportSQLiteDatabase) {
                    db.execSQL("CREATE TABLE documents (id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL, documentDate INTEGER, candidatesJson TEXT, confirmedIndices TEXT NOT NULL DEFAULT '')")
                    db.execSQL("CREATE TABLE encounters (id TEXT NOT NULL PRIMARY KEY, encounterDate INTEGER)")
                    db.execSQL("CREATE TABLE expenses (id TEXT NOT NULL PRIMARY KEY, expenseDate INTEGER)")
                    db.execSQL("CREATE TABLE medications (id TEXT NOT NULL PRIMARY KEY, startDate INTEGER)")
                }
                override fun onUpgrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit
            })
            .build()
        val helper = FrameworkSQLiteOpenHelperFactory().create(config)
        try {
            val db = helper.writableDatabase
            val zone = ZoneId.systemDefault()
            fun legacyLocalMidnight(iso: String): Long =
                LocalDate.parse(iso).atStartOfDay(zone).toInstant().toEpochMilli()

            // 单据 1：无候选日期，按当地零点毫秒存储（旧版 v1 约定）
            db.execSQL(
                "INSERT INTO documents (id, title, documentDate, candidatesJson, confirmedIndices) VALUES (?,?,?,?,?)",
                arrayOf("d1", "2026-03-18 · 检验报告", legacyLocalMidnight("2026-03-18"), null, "")
            )
            // 单据 2：已确认候选里有原始日期字符串，应优先采用候选日期 2026-03-18（即使旧毫秒按当前时区是 17 日）
            db.execSQL(
                "INSERT INTO documents (id, title, documentDate, candidatesJson, confirmedIndices) VALUES (?,?,?,?,?)",
                arrayOf(
                    "d2", "检验报告",
                    legacyLocalMidnight("2026-03-17"),
                    """[{"kind":"date","provider":"rules","dateString":"2026-03-18"}]""",
                    "0"
                )
            )
            // 空值保持为空
            db.execSQL(
                "INSERT INTO documents (id, title, documentDate, candidatesJson, confirmedIndices) VALUES (?,?,?,?,?)",
                arrayOf("d3", "日期待补 · 发票", null, null, "")
            )
            db.execSQL("INSERT INTO encounters (id, encounterDate) VALUES (?,?)", arrayOf("e1", legacyLocalMidnight("2026-09-12")))
            db.execSQL("INSERT INTO expenses (id, expenseDate) VALUES (?,?)", arrayOf("x1", legacyLocalMidnight("2026-03-18")))
            db.execSQL("INSERT INTO medications (id, startDate) VALUES (?,?)", arrayOf("m1", legacyLocalMidnight("2026-05-01")))

            AppDatabase.MIGRATION_1_2.migrate(db)

            fun readDate(sql: String): Long? = db.query(sql).use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
            }
            val expectedMar18 = CalendarDates.parseIsoToUtcMillis("2026-03-18")
            assertEquals(expectedMar18, readDate("SELECT documentDate FROM documents WHERE id='d1'"))
            assertEquals("已确认候选中的原始日期应优先", expectedMar18, readDate("SELECT documentDate FROM documents WHERE id='d2'"))
            assertNull("空日期迁移后仍为空", readDate("SELECT documentDate FROM documents WHERE id='d3'"))
            assertEquals(CalendarDates.parseIsoToUtcMillis("2026-09-12"), readDate("SELECT encounterDate FROM encounters WHERE id='e1'"))
            assertEquals(expectedMar18, readDate("SELECT expenseDate FROM expenses WHERE id='x1'"))
            assertEquals(CalendarDates.parseIsoToUtcMillis("2026-05-01"), readDate("SELECT startDate FROM medications WHERE id='m1'"))
            // 迁移后的值按 UTC 还原必须等于原日历日期（与当前设备时区无关）
            assertEquals("2026-03-18", CalendarDates.formatUtcMillis(readDate("SELECT documentDate FROM documents WHERE id='d1'")!!))
        } finally {
            helper.close()
        }
    }
}
