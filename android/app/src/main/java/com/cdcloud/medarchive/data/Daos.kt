package com.cdcloud.medarchive.data

import androidx.room.Dao
import androidx.room.Delete
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Update
import kotlinx.coroutines.flow.Flow

@Dao
interface MemberDao {
    @Query("SELECT * FROM members ORDER BY createdAt ASC")
    fun observeAll(): Flow<List<MemberEntity>>

    @Query("SELECT * FROM members ORDER BY createdAt ASC")
    suspend fun all(): List<MemberEntity>

    @Query("SELECT * FROM members WHERE id = :id")
    suspend fun byId(id: String): MemberEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: MemberEntity)

    @Delete
    suspend fun delete(item: MemberEntity)
}

@Dao
interface EncounterDao {
    @Query("SELECT * FROM encounters ORDER BY COALESCE(encounterDate, createdAt) DESC")
    fun observeAll(): Flow<List<EncounterEntity>>

    @Query("SELECT * FROM encounters")
    suspend fun all(): List<EncounterEntity>

    @Query("SELECT * FROM encounters WHERE memberId = :memberId")
    suspend fun forMember(memberId: String): List<EncounterEntity>

    @Query("SELECT * FROM encounters WHERE id = :id")
    suspend fun byId(id: String): EncounterEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: EncounterEntity)

    @Delete
    suspend fun delete(item: EncounterEntity)
}

@Dao
interface DocumentDao {
    @Query("SELECT * FROM documents ORDER BY createdAt DESC")
    fun observeAll(): Flow<List<DocumentEntity>>

    @Query("SELECT * FROM documents")
    suspend fun all(): List<DocumentEntity>

    @Query("SELECT * FROM documents WHERE id = :id")
    suspend fun byId(id: String): DocumentEntity?

    @Query("SELECT * FROM documents WHERE sha256 = :sha")
    suspend fun bySha(sha: String): DocumentEntity?

    @Query("SELECT * FROM documents WHERE memberId = :memberId")
    suspend fun forMember(memberId: String): List<DocumentEntity>

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insert(item: DocumentEntity): Long

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: DocumentEntity)

    @Update
    suspend fun update(item: DocumentEntity)

    @Delete
    suspend fun delete(item: DocumentEntity)
}

@Dao
interface IndicatorDao {
    @Query("SELECT * FROM indicators ORDER BY canonicalName ASC")
    fun observeAll(): Flow<List<IndicatorEntity>>

    @Query("SELECT * FROM indicators")
    suspend fun all(): List<IndicatorEntity>

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertIgnore(item: IndicatorEntity): Long

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: IndicatorEntity)

    @Update
    suspend fun update(item: IndicatorEntity)
}

@Dao
interface ObservationDao {
    @Query("SELECT * FROM observations WHERE isConfirmed = 1 ORDER BY observedAt ASC")
    fun observeConfirmed(): Flow<List<ObservationEntity>>

    @Query("SELECT * FROM observations")
    suspend fun all(): List<ObservationEntity>

    @Query("SELECT * FROM observations WHERE documentId = :docId")
    suspend fun forDocument(docId: String): List<ObservationEntity>

    @Query("SELECT * FROM observations WHERE memberId = :memberId")
    suspend fun forMember(memberId: String): List<ObservationEntity>

    @Query("SELECT * FROM observations WHERE id = :id")
    suspend fun byId(id: String): ObservationEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: ObservationEntity)

    @Delete
    suspend fun delete(item: ObservationEntity)
}

@Dao
interface ExpenseDao {
    @Query("SELECT * FROM expenses WHERE isConfirmed = 1 ORDER BY COALESCE(expenseDate, 0) DESC")
    fun observeConfirmed(): Flow<List<ExpenseEntity>>

    @Query("SELECT * FROM expenses")
    suspend fun all(): List<ExpenseEntity>

    @Query("SELECT * FROM expenses WHERE documentId = :docId")
    suspend fun forDocument(docId: String): List<ExpenseEntity>

    @Query("SELECT * FROM expenses WHERE id = :id")
    suspend fun byId(id: String): ExpenseEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: ExpenseEntity)

    @Delete
    suspend fun delete(item: ExpenseEntity)
}

@Dao
interface MedicationDao {
    @Query("SELECT * FROM medications WHERE isConfirmed = 1 ORDER BY COALESCE(startDate, 0) DESC")
    fun observeConfirmed(): Flow<List<MedicationEntity>>

    @Query("SELECT * FROM medications")
    suspend fun all(): List<MedicationEntity>

    @Query("SELECT * FROM medications WHERE documentId = :docId")
    suspend fun forDocument(docId: String): List<MedicationEntity>

    @Query("SELECT * FROM medications WHERE id = :id")
    suspend fun byId(id: String): MedicationEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: MedicationEntity)

    @Delete
    suspend fun delete(item: MedicationEntity)
}

@Dao
interface ConditionDao {
    @Query("SELECT * FROM conditions WHERE isActive = 1 ORDER BY name ASC")
    fun observeActive(): Flow<List<ConditionEntity>>

    @Query("SELECT * FROM conditions")
    suspend fun all(): List<ConditionEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: ConditionEntity)
}
