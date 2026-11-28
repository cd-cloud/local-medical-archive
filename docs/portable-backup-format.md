# 可移植备份包格式(`lma-portable-v1`,扩展名 `.lma-backup`)

iOS 独立版与桌面/服务端(就诊助手)共用的双向互传格式。不依赖特定数据库内部结构,
支持 AirDrop、「文件」App 或网页上传,可选 AES-256-GCM 口令加密。

## 1. 容器结构(ZIP,Stored / 方法 0,UTF-8 文件名标志位 `0x0800`)

```text
manifest.json       # 格式版本、时间、是否加密、KDF 参数、单据数
data.json           # 未加密时的 lma-portable-v1 JSON 负载
data.enc            # 加密时的 AES-256-GCM(nonce 12B || ciphertext || tag 16B)
originals/<file>    # 全部原始单据(iOS 为 <sha256>.<ext>;桌面导入时重新写入 Paperless)
checksums.txt       # 每行 "<sha256>  <相对路径>"(不含自身)
```

`manifest.json` 字段:

```json
{
  "format": "lma-portable-v1",
  "createdAt": "2026-11-26T09:00:00.000Z",
  "appVersion": "0.1.0",
  "encrypted": true,
  "kdf": "HKDF-SHA256-128bit-info-lma-backup-v1",
  "saltHex": "<32 hex chars / 16 bytes>",
  "documentsCount": 5
}
```

## 2. 加密算法(与 iOS CryptoKit 完全互通)

1. `salt = random(16 bytes)`,以 hex 存入 `manifest.saltHex`;
2. **口令预拉伸(100,000 轮 SHA-256)**:
   - `m = SHA256(utf8(password))`
   - 重复 100,000 次: `m = SHA256(m || salt)`
3. **HKDF-SHA256**:
   - `ikm = m`, `salt = salt`, `info = ASCII("lma-backup-v1")`, `L = 32 bytes`
4. **AES-256-GCM**:
   - `nonce = random(12 bytes)`, `aad = nil`
   - `data.enc = nonce || ciphertext || tag(16 bytes)`(即 Apple CryptoKit `AES.GCM.SealedBox.combined`)

## 3. `data.json` 顶层字段

| 字段 | 说明 |
| --- | --- |
| `format` | 固定 `"lma-portable-v1"` |
| `createdAt` | ISO-8601 UTC 时间 |
| `source` | `"ios"` 或 `"desktop"` |
| `members` | `{id, displayName, birthYear, notes, createdAt}` |
| `encounters` | `{id, memberId, encounterDate(YYYY-MM-DD), hospital, department, encounterType, diagnosisText, summaryText, sourceType, createdAt}` |
| `documents` | `{id, memberId, encounterId, title, documentType, documentDate, hospital, archiveFile, originalFilename, mimeType, sha256, ocrText, ocrEngine, isReady, candidates?, confirmedIndices, rejectedIndices, createdAt}` |
| `conditions` | `{id, name, aliases, isActive, encounterIds[], documentIds[]}` |
| `indicators` | `{id, categoryName, canonicalName, aliases[], commonUnits[], loinc, isActive}` |
| `observations` | `{id, memberId, encounterId, indicatorId, documentId, observedAt(ISO-8601), valueNumeric, valueText, unit, referenceLow, referenceHigh, referenceText, hospitalOrLab, sourceSnippet, sourceType, isConfirmed}` |
| `actionItems` | `{id, memberId, encounterId, documentId, actionType, title, instructionsText, dueAt(YYYY-MM-DD), status(pending/done/cancelled), sourceSnippet, sourceType}` |
| `expenses` | `{id, encounterId, documentId, expenseDate, totalAmountCents, selfPayAmountCents, insurancePaidAmountCents, reimbursedAmountCents, reimbursementStatus, notes, sourceType, isConfirmed}` |

## 4. 合并与单一原件约束

- 实体按 `id`(UUID)幂等合并;字典按名称(忽略大小写)合并别名;
- **家庭成员**先按 UUID 匹配,未命中再按去除首尾空格、忽略大小写的 `displayName` 合并,
  并补全本地空缺的 `birthYear` / `notes`,避免两端各自建档后出现两个同名家人;
- 单据若本地已存在相同 `sha256`,直接复用已有引用并补全空缺的成员/就诊归属,不重复存储原件;
- **外键重映射**:导入指标、费用、待办与疾病关联时,`documentId` / `encounterId` / `memberId`
  一律经合并映射表解析为本地真实实体 ID,防止同哈希去重后产生悬空引用;
- **内容级去重**:两端独立扫描同一单据时,按「成员+指标+数值+日期」「成员+标题+截止日」
  「就诊+总金额+日期」跳过重复记录;
- `documents[].candidates` 为可选的解析候选数组(camelCase,与 iOS `ParsedCandidate` 兼容,
  `id` 可省略)。桌面端导出时携带最新一次成功分析的候选与 Paperless OCR 文本;
  iOS 导入旧版备份若仅有 OCR 文本则本地重解析候选,既无候选也无 OCR 文本时标记为待识别;
- 桌面端导入 iOS 备份包时,新原件通过 `DocumentArchiveAdapter` 写入当前唯一活动归档后端
  (Paperless),异步任务由后台轮询同步,绝不建立第二份原件库。
