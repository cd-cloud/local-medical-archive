import Foundation
import CryptoKit
var results: [[String: String]] = []
func check(_ id: String, _ title: String, _ condition: Bool, _ actual: String) {
 results.append(["id": id, "title": title, "status": condition ? "PASS" : "FAIL", "actual":actual])
 print("\(id) \(condition ? "PASS" : "FAIL") \(title): \(actual)")
}
let parser = MedicalTextParser()
let report="虚构测试医院 检验报告单\n报告日期:2026-11-20\nGLU 空腹血糖 8.72 ↑ mmol/L 3.9-6.1\nHbA1c 糖化血红蛋白 7.8 ↑ % 4.0-6.0"
let c=parser.parse(text:report)
check("HOST-01","中文检验报告解析",c.contains{$0.kind == .observation && $0.name == "空腹血糖" && $0.valueNumeric == 8.72 && $0.referenceHigh == 6.1}, c.map{$0.displaySummary}.joined(separator:";"))
let blank=parser.parse(text:"")
check("HOST-02","空输入不产生指标费用",!blank.contains{$0.kind == .observation || $0.kind == .expense},"\(blank.count) candidates")
let unicode=parser.parse(text:"🧪家人<&>\n"+report+"\n✅阴性")
check("HOST-03","Emoji特殊字符不破坏有效行",unicode.contains{$0.name == "空腹血糖" && $0.valueNumeric == 8.72},"\(unicode.count) candidates")
let start=Date();let long=parser.parse(text:String(repeating:"这是虚构说明文字🧪\n",count:10000)+report)
check("HOST-04","十万字量级尾部报告可提取",long.contains{$0.name == "空腹血糖"},"\(Date().timeIntervalSince(start)) seconds (host only)")
let invoice=parser.parse(text:"某某医院 住院收费票据\n总费用:1200.00 元\n医保统筹支付:900.00 元\n个人自付:300.00 元").filter{$0.kind == .expense}
check("HOST-05","费用合并与分精度",invoice.count == 1 && invoice[0].amountYuan == "1200.00" && MoneyParser.toCents(invoice[0].amountYuan) == 120000,"\(invoice.map{$0.displaySummary})")
check("HOST-06","非法金额拒绝",MoneyParser.toCents("48,6") == nil && MoneyParser.toCents("12abc") == nil && MoneyParser.toCents("-1") == nil,"48,6 / 12abc / -1")
let huge=MoneyParser.toCents("999999999999999999.99")
check("HOST-07","超范围金额拒绝而不绕回其他金额",huge == nil,"input=999999999999999999.99 yuan, returned cents=\(String(describing:huge))")
for (id,value) in [("HOST-08","nan"),("HOST-09","inf"),("HOST-10","1e309")] {
 let p=ObservationValueParser.parse(value)
 check(id,"拒绝非有限数值 \(value)",p.numeric == nil || p.numeric!.isFinite,"numeric=\(String(describing:p.numeric)), text=\(String(describing:p.text))")
}
let inequality=ObservationValueParser.parse("<0.01")
check("HOST-11","不等号结果保留",inequality.numeric == 0.01 && inequality.text == "<0.01","\(inequality)")
let safe=TextRedactor.deidentify("姓名：张三 电话：13800138000 门诊号：1234567890")
check("HOST-12","标准标签脱敏",!safe.contains("张三") && !safe.contains("13800138000") && !safe.contains("1234567890"),safe)
let foreign=TextRedactor.deidentify("姓名：Alice Zhang\n姓名：阿依古丽·测试\n住址：虚构路88号")
check("HOST-13","姓名变体脱敏",!foreign.contains("Alice Zhang") && !foreign.contains("古丽·测试"),foreign)
let a=ParsedCandidate(kind:.observation,provider:"test",name:"空腹血糖",valueNumeric:7.2,unit:"mmol/L",referenceHigh:6.1)
var b=a;b.referenceHigh=7.8
check("HOST-14","参考区间变更须重新核对",a.fingerprint != b.fingerprint,"fingerprints equal=\(a.fingerprint == b.fingerprint)")
let zip=try ZipArchive.write(entries:[("原件/报告.txt",Data(report.utf8))]);let zipRead=try ZipArchive.read(data:zip)
check("HOST-15","ZIP中文往返",zipRead["原件/报告.txt"] == Data(report.utf8),"\(zip.count) bytes")
var corrupt=zip;corrupt[55] ^= 1
var rejected=false;do{_ = try ZipArchive.read(data:corrupt)}catch{rejected=true}
check("HOST-16","ZIP篡改拒绝",rejected,"rejected=\(rejected)")
let emptyZIP=try ZipArchive.write(entries:[]);let emptyRead=try ZipArchive.read(data:emptyZIP);check("HOST-17","空ZIP往返",emptyRead.isEmpty,"\(emptyZIP.count) bytes")
for (id, url) in [("HOST-18", "https://10.attacker.example"), ("HOST-19", "https://192.168.attacker.example"), ("HOST-20", "https://172.16.attacker.example")] {
 let local = AIEndpointPolicy.isLocal(url)
 check(id,"公网域名不判定为本地端点",!local,"url=\(url), isLocal=\(local)")
}

for url in ["http://127.0.0.1:11434", "http://10.1.2.3", "http://192.168.1.2", "http://172.16.0.1", "http://172.31.255.255", "http://[::1]", "http://[fd00::1]", "http://box.local"] {
 check("LOCAL-\(url)","私有地址",AIEndpointPolicy.isLocal(url),url)
}
for url in ["https://172.32.0.1", "https://172.15.0.1", "https://192.169.0.1", "https://localhost.evil.example", "file:///tmp/a", "https://user:pass@localhost", "https://[::ffff:8.8.8.8]"] {
 check("REMOTE-\(url)","非本机地址或非法地址",!AIEndpointPolicy.isLocal(url),url)
}
var invalidRange = false
 do { _ = try ObservationValueParser.validated("7.2", low:"10", high:"1") } catch { invalidRange = true }
check("RANGE-01","反向区间拒绝",invalidRange,"rejected=\(invalidRange)")
for bound in ["nan","inf","1e309","abc"] {
 var rejected = false
 do { _ = try ObservationValueParser.validated("阴性", low: bound, high: "") } catch { rejected = true }
 check("RANGE-\(bound)","非法参考范围拒绝",rejected,bound)
}
let secret = Data("%PDF-secret-original-🧪".utf8)
let manifest = BackupManifest(format: PortableBackup.currentFormat, createdAt: "2026-12-03T00:00:00Z", appVersion: "test", encrypted: true, documentsCount: 1)
let memberID = "33333333-3333-3333-3333-333333333333"
let originalHash = SHA256.hash(data:secret).map { String(format:"%02x",$0) }.joined()
let portable = PortableBackup(createdAt:manifest.createdAt, source:"ios",
    members:[.init(id:memberID, displayName:"跨平台虚构测试", birthYear:nil, notes:nil, createdAt:manifest.createdAt)],
    encounters:[], documents:[.init(id:"44444444-4444-4444-4444-444444444444", memberId:memberID,
        encounterId:nil, title:"互通测试原件", documentType:nil, documentDate:nil, hospital:nil,
        archiveFile:"originals/secret.pdf", originalFilename:"secret.pdf", mimeType:"application/pdf",
        sha256:originalHash, ocrText:nil, ocrEngine:"none", isReady:false,
        confirmedIndices:[], rejectedIndices:[], createdAt:manifest.createdAt)],
    conditions:[], indicators:[], observations:[], expenses:[])
let payload = try JSONEncoder().encode(portable)
let archive = try BackupArchiveCodec.encode(payload: payload, originals:["originals/secret.pdf":secret], password:"回归-pw", manifest:manifest)
let outside = try ZipArchive.read(data: archive)
check("BACKUP-01","密码备份不暴露原件",Set(outside.keys) == Set(["payload.enc","manifest.json","checksums.txt"]) && !outside.values.contains(secret),"outer=\(outside.keys.sorted())")
let opened = try BackupArchiveCodec.decode(archive, password:"回归-pw")
check("BACKUP-02","密码解密恢复全部原件",opened.files["originals/secret.pdf"] == secret && opened.payload == payload,"inner=\(opened.files.keys.sorted())")
var wrong = false; do { _ = try BackupArchiveCodec.decode(archive,password:"wrong") } catch { wrong = true }
check("BACKUP-03","错误密码拒绝",wrong,"rejected=\(wrong)")
var missing = outside; missing.removeValue(forKey:"payload.enc")
let broken = try ZipArchive.write(entries:missing.map { ($0.key,$0.value) })
var missingRejected = false; do { _ = try BackupArchiveCodec.decode(broken,password:"回归-pw") } catch { missingRejected = true }
check("BACKUP-04","清单中丢失文件拒绝",missingRejected,"rejected=\(missingRejected)")
var duplicateRejected = false; do { _ = try ZipArchive.write(entries:[("a",secret),("a",secret)]) } catch { duplicateRejected = true }
check("ZIP-DUP","重复路径拒绝",duplicateRejected,"rejected=\(duplicateRejected)")
var traversalRejected = false; do { _ = try ZipArchive.write(entries:[("../secret",secret)]) } catch { traversalRejected = true }
check("ZIP-PATH","目录穿越拒绝",traversalRejected,"rejected=\(traversalRejected)")
if let fixture = ProcessInfo.processInfo.environment["LMA_CORE_EXPORT"] {
 try archive.write(to:URL(fileURLWithPath:fixture))
}
if let desktop = ProcessInfo.processInfo.environment["LMA_CORE_IMPORT"] {
 let opened = try BackupArchiveCodec.decode(Data(contentsOf:URL(fileURLWithPath:desktop)),password:"desktop-pw")
 let dto = try JSONDecoder().decode(PortableBackup.self, from: opened.payload)
 let originalPath = dto.documents.first?.archiveFile ?? ""
 check("CROSS-PLATFORM","Python新版备份可由Swift解密",opened.files[originalPath] == Data("desktop-original".utf8),"desktop→Swift")
}
let tightLimits = BackupArchiveLimits(maxArchiveBytes: 64 * 1024, maxOriginalBytes: 32 * 1024, maxMetadataBytes: 16 * 1024, maxEntries: 16, overheadReserve: 4 * 1024)
let tightPack = try BackupArchiveCodec.encode(
    payload: payload, originals: ["originals/a.jpg": Data(repeating: 1, count: 10 * 1024)],
    password: "回归-pw", manifest: manifest, limits: tightLimits
)
let tightOpened = try BackupArchiveCodec.decode(tightPack, password: "回归-pw", limits: tightLimits)
check("BACKUP-05", "读写共用可配置容量边界", tightOpened.files["originals/a.jpg"]?.count == 10 * 1024 && BackupArchiveCodec.needsPassword(tightPack, limits: tightLimits), "tight roundtrip")
var oversizeRejected = false
do {
    _ = try BackupArchiveCodec.encode(
        payload: payload, originals: ["originals/big.jpg": Data(repeating: 2, count: 40 * 1024)],
        password: "回归-pw", manifest: manifest, limits: tightLimits
    )
} catch BackupError.archiveTooLarge { oversizeRejected = true } catch {}
let generousLimits = BackupArchiveLimits(maxArchiveBytes: 256 * 1024, maxOriginalBytes: 128 * 1024, overheadReserve: 8 * 1024)
let legacyBig = try BackupArchiveCodec.encode(
    payload: payload, originals: ["originals/big.jpg": Data(repeating: 3, count: 80 * 1024)],
    password: "回归-pw", manifest: manifest, limits: generousLimits
)
check("BACKUP-06", "超限明确报错且历史大包仍识别加密", oversizeRejected && BackupArchiveCodec.needsPassword(legacyBig, limits: tightLimits), "oversize=\(oversizeRejected)")
let deskCandJSON = """
[{"kind":"observation","provider":"rule","name":"肌酐","valueNumeric":68.5,"unit":"umol/L"},
 {"kind":"action_item","provider":"rule","name":"1周后复查"},
 {"kind":"expense","provider":"rule","amountYuan":"120.00"}]
"""
let remapped = try CandidateSnapshotDecoder.decode(data: Data(deskCandJSON.utf8), confirmedIndices: [0], rejectedIndices: [2])
check("BACKUP-07", "未知候选跳过且核对下标重映射", remapped.items.count == 2 && remapped.confirmedIndices == [0] && remapped.rejectedIndices == [1], "confirmed=\(remapped.confirmedIndices), rejected=\(remapped.rejectedIndices)")
var corruptRejected = false
do {
    _ = try CandidateSnapshotDecoder.decode(data: Data(#"[{"kind":"observation","valueNumeric":"bad"}]"#.utf8), confirmedIndices: [], rejectedIndices: [])
} catch is CandidateSnapshotError { corruptRejected = true } catch {}
check("BACKUP-08", "已知候选字段损坏明确拒绝", corruptRejected, "rejected=\(corruptRejected)")
let hugeSum = MoneyParser.sumCents([Int.max, Int.max])
check("MONEY-SUM", "历史大额加总不溢出且保留分精度", MoneyParser.formatYuan(hugeSum) == "¥184467440737095516.14", MoneyParser.formatYuan(hugeSum))
for (key, own, insurance, blocked) in [("INS", "0", "120", true), ("SUM", "60", "60", true), ("OK", "20", "80", false), ("GAP", "10", "60", false)] {
    let result = ExpenseAmountValidator.validate(total: "100", selfPay: own, insurance: insurance)
    check("EXPENSE-\(key)", "自付与医保校验", (result.blockingMessage != nil) == blocked && (result.differenceHint != nil) == (key == "GAP"), result.blockingMessage ?? result.differenceHint ?? "可保存")
}
check("LAUNCH-CAP-01", "首发冻结外部 AI 与增值服务单一配置", !LaunchCapabilities.externalAIEnabled && !AppConfig.externalAIEnabled && !LaunchCapabilities.cloudSyncEnabled && !LaunchCapabilities.membershipEnabled && !LaunchCapabilities.adsEnabled, "externalAI=\(LaunchCapabilities.externalAIEnabled)")
let json = try JSONSerialization.data(withJSONObject: results,options:[.prettyPrinted,.sortedKeys])
if let path = ProcessInfo.processInfo.environment["LMA_CORE_RESULTS"] { try json.write(to:URL(fileURLWithPath:path)) }
print("\(results.filter { $0["status"] == "PASS" }.count)/\(results.count) checks passed (macOS core logic only)")
if results.contains(where: { $0["status"] != "PASS" }) { exit(1) }
