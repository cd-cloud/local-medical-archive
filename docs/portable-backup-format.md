# 可移植备份包格式（加密容器 v2，JSON 负载 v1）

iOS 独立版与桌面/服务端(就诊助手)共用的双向互传格式。不依赖特定数据库内部结构,
支持 AirDrop、「文件」App 或网页上传,可选 AES-256-GCM 口令加密。

## 1. 容器结构(ZIP,Stored / 方法 0,UTF-8 文件名标志位 `0x0800`)

新版密码备份的外层只包含以下三项，原件文件名与内容均在密文中：

```text
manifest.json       # format=lma-portable-v2、时间、KDF 参数、单据数
payload.enc         # AES-256-GCM 加密的完整内层 ZIP
checksums.txt       # 外层每个文件的 SHA-256，不含自身
```

解密后的内层 ZIP 包含 `data.json`、全部 `originals/<file>` 和完整的 `checksums.txt`。
不设置密码时仍导出 v1 明文容器：`manifest.json + data.json + originals/* + checksums.txt`。
原件缺失、哈希错误、清单缺项或重复路径会中止导出/导入，不再静默跳过。

旧 v1 密码包 `data.enc + originals/*` 继续支持读取，但**原件从未被密码保护**。
导入时会显示风险提示；应重新导出 v2 加密备份，妥善处理旧包。旧客户端无法读取 v2 密码包，
请先更新两端程序；无需兼容旧客户端时优先使用新版密码包。

`manifest.json` 字段:

```json
{
  "format": "lma-portable-v2",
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
   - `payload.enc = nonce || ciphertext(inner ZIP) || tag(16 bytes)`(即 Apple CryptoKit `AES.GCM.SealedBox.combined`)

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
| `medications` | `{id, memberId, encounterId, documentId, drugName, dosage, frequency, durationText, startDate(YYYY-MM-DD), isActive, notes, sourceSnippet, sourceType, isConfirmed}` |

旧版备份没有 `medications` 键时，iOS 与电脑端均按空数组兼容读取。新版电脑端（`c5e8a1b2d3f4` 迁移起）
具备 `medications` 表、`/api/medications` 接口与就诊详情用药管理，可与 iOS 双向保留用药记录；
旧版电脑端仍会忽略该字段，跨版本互传前请先升级电脑端。

## 4. 合并与单一原件约束

- 实体按 `id`(UUID)幂等合并;字典按名称(忽略大小写)合并别名;
- **家庭成员**先按 UUID 匹配,未命中再按去除首尾空格、忽略大小写的 `displayName` 合并,
  并补全本地空缺的 `birthYear` / `notes`,避免两端各自建档后出现两个同名家人;
- 单据若本地已存在相同 `sha256`,直接复用已有引用并补全空缺的成员/就诊归属,不重复存储原件;
- **外键重映射**:导入指标、费用、待办、用药与疾病关联时,`documentId` / `encounterId` / `memberId`
  一律经合并映射表解析为本地真实实体 ID,防止同哈希去重后产生悬空引用;
- **内容级去重**:两端独立扫描同一单据时,按「成员+指标+数值+日期」「成员+标题+截止日」
  「就诊+总金额+日期」跳过重复记录;两端用药均按「成员+药名+剂量+频次+开始日期」去重;
- `documents[].candidates` 为可选的解析候选数组(camelCase,与 iOS `ParsedCandidate` 兼容,
  `id` 可省略)。桌面端导出时携带最新一次成功分析的候选与 Paperless OCR 文本;
  iOS 导入旧版备份若仅有 OCR 文本则本地重解析候选,既无候选也无 OCR 文本时标记为待识别;
- 桌面端导入 iOS 备份包时,新原件通过 `DocumentArchiveAdapter` 写入当前唯一活动归档后端
  (Paperless),异步任务由后台轮询同步,绝不建立第二份原件库。

## 5. 回归验证

macOS 执行 `bash scripts/verify_ios_core.sh`，直接编译生产 ZIP、加密、解析和地址校验代码。
后端执行 `cd backend && python -m pytest -q tests/test_portable_backup.py`。
这两项不替代 iOS SwiftData 恢复和 UI 真机测试；原生套件及 `.xcresult` 由 macOS CI 保存。
