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
    version = 1,
    exportSchema = false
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

        fun get(context: Context): AppDatabase = instance ?: synchronized(this) {
            instance ?: Room.databaseBuilder(context.applicationContext, AppDatabase::class.java, "medarchive.db")
                .build()
                .also { instance = it }
        }
    }
}
