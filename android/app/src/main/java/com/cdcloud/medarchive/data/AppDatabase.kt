package com.cdcloud.medarchive.data

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.TypeConverter
import androidx.room.TypeConverters

class Converters {
    @TypeConverter
    fun fromStringList(value: List<String>): String =
        if (value.isEmpty()) "" else value.joinToString("\u001F")

    @TypeConverter
    fun toStringList(value: String): List<String> =
        if (value.isEmpty()) emptyList() else value.split("\u001F")

    @TypeConverter
    fun fromIntList(value: List<Int>): String = value.joinToString(",")

    @TypeConverter
    fun toIntList(value: String): List<Int> =
        if (value.isBlank()) emptyList() else value.split(",").mapNotNull { it.toIntOrNull() }
}

@Database(
    entities = [
        MemberEntity::class, EncounterEntity::class, DocumentEntity::class,
        IndicatorEntity::class, ObservationEntity::class, ExpenseEntity::class,
        MedicationEntity::class, ConditionEntity::class
    ],
    version = 2,
    exportSchema = true
)
@TypeConverters(Converters::class)
abstract class AppDatabase : RoomDatabase() {
    abstract fun memberDao(): MemberDao
    abstract fun encounterDao(): EncounterDao
    abstract fun documentDao(): DocumentDao
    abstract fun indicatorDao(): IndicatorDao
    abstract fun observationDao(): ObservationDao
    abstract fun expenseDao(): ExpenseDao
    abstract fun medicationDao(): MedicationDao
    abstract fun conditionDao(): ConditionDao

    companion object {
        @Volatile private var instance: AppDatabase? = null

        /**
         * v1 → v2：将「当地零点毫秒」存储的日历日期统一迁移为「同一日历日期的 UTC 零点毫秒」，
         * 解决跨时区或夏令时切换后报告日/就诊日显示成前一天的问题；单据优先采用已确认候选中的原始日期字符串。
         */
        val MIGRATION_1_2 = object : androidx.room.migration.Migration(1, 2) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                val zone = java.time.ZoneId.systemDefault()
                val calendar = com.cdcloud.medarchive.core.backup.CalendarDates
                fun migrateColumn(table: String, pk: String, column: String, preferCandidateDate: Boolean = false) {
                    val sql = if (preferCandidateDate) {
                        "SELECT $pk, $column, candidatesJson, confirmedIndices FROM $table WHERE $column IS NOT NULL"
                    } else {
                        "SELECT $pk, $column FROM $table WHERE $column IS NOT NULL"
                    }
                    db.query(sql).use { cursor ->
                        val updates = ArrayList<Pair<Long, String>>()
                        while (cursor.moveToNext()) {
                            val id = cursor.getString(0)
                            val oldMs = cursor.getLong(1)
                            var preferredIso: String? = null
                            if (preferCandidateDate && !cursor.isNull(2)) {
                                val rawJson = cursor.getString(2)
                                val confirmed = if (cursor.isNull(3)) emptyList() else cursor.getString(3).split(",").mapNotNull { it.trim().toIntOrNull() }
                                val decoded = com.cdcloud.medarchive.core.model.CandidateListCodec.decode(rawJson, confirmed, emptyList())
                                preferredIso = decoded.candidates.firstOrNull {
                                    it.kind == com.cdcloud.medarchive.core.model.CandidateKind.DATE && !it.dateString.isNullOrBlank()
                                }?.dateString
                            }
                            val newMs = calendar.migrateLegacyMillisToUtcMillis(oldMs, zone, preferredIso)
                            if (newMs != oldMs) updates.add(newMs to id)
                        }
                        updates.forEach { (ms, id) ->
                            db.execSQL("UPDATE $table SET $column = ? WHERE $pk = ?", arrayOf(ms, id))
                        }
                    }
                }
                migrateColumn("documents", "id", "documentDate", preferCandidateDate = true)
                migrateColumn("encounters", "id", "encounterDate")
                migrateColumn("expenses", "id", "expenseDate")
                migrateColumn("medications", "id", "startDate")
            }
        }

        fun get(context: Context): AppDatabase = instance ?: synchronized(this) {
            instance ?: Room.databaseBuilder(context.applicationContext, AppDatabase::class.java, "medarchive.db")
                .addMigrations(MIGRATION_1_2)
                .build()
                .also { instance = it }
        }
    }
}
