#if DEBUG
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

@MainActor
enum UITestScaleSeeder {
    static let markerKey = "lma.uitest.seededTwoYear.v1"
    static let memberNames = ["压测家人1", "压测家人2", "压测家人3", "压测家人4", "压测家人5"]

    static func seedTwoYearArchiveIfNeeded(context: ModelContext) -> UUID? {
        if UserDefaults.standard.bool(forKey: markerKey),
           let existing = try? context.fetch(FetchDescriptor<FamilyMember>()).first(where: { $0.displayName == memberNames[0] }) {
            return existing.id
        }
        if let existing = (try? context.fetch(FetchDescriptor<FamilyMember>()))?.first(where: { $0.displayName == memberNames[0] }) {
            UserDefaults.standard.set(true, forKey: markerKey)
            return existing.id
        }

        let t0 = Date()
        let store = DocumentStore()
        let hospitals = ["市第一人民医院", "北京大学人民医院", "协和医院", "慈铭体检中心", "中医院"]
        let depts = ["内分泌科", "消化内科", "心内科", "呼吸科", "眼科"]
        let kinds: [(EncounterKind, [DocumentKind])] = [
            (.outpatient, [.labReport, .labReport, .imagingReport, .prescription, .invoice]),
            (.exam, [.labReport, .imagingReport, .imagingReport, .invoice, .other]),
            (.checkup, [.labReport, .imagingReport, .imagingReport, .imagingReport, .invoice]),
        ]
        let kindTitles: [DocumentKind: String] = [
            .labReport: "血常规生化检验报告",
            .imagingReport: "胃镜与CT影像检查报告",
            .prescription: "门诊用药处方",
            .invoice: "医疗收费发票",
            .other: "检查导引申请单",
            .outpatientRecord: "门诊病历",
        ]

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

        var members: [FamilyMember] = []
        var allEncounters: [Encounter] = []
        var allDocuments: [MedicalDocument] = []
        let existingIndicators = (try? context.fetch(FetchDescriptor<IndicatorDefinition>())) ?? []
        let glucoseIndicator = existingIndicators.first(where: { $0.canonicalName.contains("血糖") || $0.canonicalName.contains("葡萄糖") }) ?? existingIndicators.first

        for (mIdx, name) in memberNames.enumerated() {
            let member = FamilyMember(displayName: name, birthYear: 1955 + mIdx * 8)
            members.append(member)
        }

        for mIdx in 0..<5 {
            let member = members[mIdx]
            for eIdx in 0..<60 {
                // 2024-01-05 起每 7 天一次，两年半内自然铺开
                let dayOffset = eIdx * 7 + mIdx * 3
                guard let date = calendar.date(byAdding: .day, value: dayOffset, to: Date(timeIntervalSince1970: 1_704_412_800)) else { continue }
                let kindEntry = kinds[(eIdx + mIdx) % kinds.count]
                let hospital = hospitals[(eIdx + mIdx) % hospitals.count]
                let dept = kindEntry.0 == .outpatient ? depts[(eIdx + mIdx) % depts.count] : nil
                let examItems = kindEntry.0 == .exam ? "胃镜、验血" : (kindEntry.0 == .checkup ? "全身体检、内镜" : nil)
                let enc = Encounter(
                    member: member, encounterDate: date, hospital: hospital, department: dept,
                    kind: kindEntry.0, diagnosisText: "复查随访，指标基本平稳", summaryText: nil, examItemsText: examItems
                )
                allEncounters.append(enc)

                let docKinds = kindEntry.1
                for docKind in docKinds {
                    let globalIndex = allDocuments.count
                    let titleBase = kindTitles[docKind] ?? "医疗单据"
                    let month = calendar.component(.month, from: date)
                    let keyword = docKind == .labReport ? "血常规 白细胞 葡萄糖" : (docKind == .imagingReport ? "内镜 胃镜" : titleBase)
                    let title = "\(titleBase) \(String(format: "%04d", globalIndex + 1))"
                    guard let jpeg = makeJPEGData(seed: globalIndex + 1) else { continue }
                    guard let saved = try? store.save(data: jpeg, originalFileName: "\(title).jpg") else { continue }
                    let doc = MedicalDocument(
                        member: member, title: title, storedFileName: saved.storedFileName,
                        originalFileName: "\(title).jpg", mimeType: "image/jpeg", sha256: saved.sha256, ocrEngine: "seed"
                    )
                    doc.encounter = enc
                    doc.kindRaw = docKind.rawValue
                    doc.documentDate = date
                    doc.hospital = hospital
                    doc.isReady = true
                    doc.ocrText = "\(hospital)\n\(month)月检查\n\(keyword)\n报告编号 \(globalIndex + 1)\n白细胞 6.2 10^9/L 葡萄糖 5.1 mmol/L"
                    doc.createdAt = date
                    allDocuments.append(doc)

                    if docKind == .invoice {
                        let exp = ExpenseRecord(
                            encounter: enc, expenseDate: date, totalCents: 15_000 + (globalIndex % 90_000),
                            selfPayCents: 8_000 + (globalIndex % 40_000), status: .notSubmitted,
                            notes: "压测费用", document: doc, sourceType: "manual", isConfirmed: true, member: member
                        )
                        context.insert(exp)
                    }
                    if docKind == .prescription {
                        let med = MedicationRecord(
                            member: member, drugName: "盐酸二甲双胍片", dosage: "0.5g", frequency: "每日两次",
                            startDate: date, document: doc, encounter: enc, sourceType: "seed", isConfirmed: true
                        )
                        context.insert(med)
                    }
                    if docKind == .labReport, let indicator = glucoseIndicator {
                        let obs = ObservationRecord(
                            member: member, indicator: indicator, observedAt: date,
                            valueNumeric: 4.6 + Double(globalIndex % 35) / 10.0, unit: "mmol/L",
                            referenceLow: 3.9, referenceHigh: 6.1, hospitalOrLab: hospital,
                            document: doc, encounter: enc, sourceType: "seed", isConfirmed: true
                        )
                        context.insert(obs)
                    }
                }
            }
        }

        // 给每位家人建一个事项收纳前 5 次就诊（同一件事看几次医院）
        var collections: [CareCollection] = []
        for member in members {
            let memberEncs = allEncounters.filter { $0.member?.id == member.id }.prefix(5)
            let col = CareCollection(member: member, name: "\(member.displayName)的复查事项", note: "跨次复查收纳", isDone: false)
            collections.append(col)
            for enc in memberEncs { enc.collection = col }
        }

        let result = Persistence.update(context) {
            for m in members { context.insert(m) }
            for e in allEncounters { context.insert(e) }
            for c in collections { context.insert(c) }
            for d in allDocuments { context.insert(d) }
        }
        guard result else { return nil }
        UserDefaults.standard.set(true, forKey: markerKey)
        let elapsed = Date().timeIntervalSince(t0)
        print("[SCALE-SEED] members=\(members.count) encounters=\(allEncounters.count) docs=\(allDocuments.count) seconds=\(String(format: "%.2f", elapsed))")
        return members.first?.id
    }

    private static func makeJPEGData(seed: Int) -> Data? {
        let width = 360, height = 480
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var state = UInt64(seed) &* 6364136223846793005 &+ 1442695040888963407
        for bar in 0..<12 {
            state = state &* 2862933555777941757 &+ 3037000493
            let hue = Double((state >> 32) % 100) / 100.0
            ctx.setFillColor(CGColor(red: 0.3 + 0.6 * hue, green: 0.5, blue: 0.8 - 0.5 * hue, alpha: 1))
            ctx.fill(CGRect(x: 20 + bar * 3, y: 30 + bar * 34, width: 240 + Int(state % 80), height: 18))
        }
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

@MainActor
enum UITestSummaryDumper {
    static func writeSummary(context: ModelContext, tag: String) throws -> URL {
        guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupID) else {
            throw NSError(domain: "UITestSummaryDumper", code: 1, userInfo: [NSLocalizedDescriptionKey: "App Group 容器不可用"])
        }
        let dir = groupURL.appendingPathComponent("UITestSummaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let members = (try? context.fetch(FetchDescriptor<FamilyMember>())) ?? []
        let encounters = (try? context.fetch(FetchDescriptor<Encounter>())) ?? []
        let documents = (try? context.fetch(FetchDescriptor<MedicalDocument>())) ?? []
        let expenses = (try? context.fetch(FetchDescriptor<ExpenseRecord>())) ?? []
        let observations = (try? context.fetch(FetchDescriptor<ObservationRecord>())) ?? []
        let medications = (try? context.fetch(FetchDescriptor<MedicationRecord>())) ?? []
        let collections = (try? context.fetch(FetchDescriptor<CareCollection>())) ?? []
        let store = DocumentStore()

        func s(_ v: String?) -> String { v ?? "" }
        func epoch(_ d: Date?) -> Int64 { d.map { Int64($0.timeIntervalSince1970.rounded()) } ?? 0 }
        func sortedStrings(_ uuids: [UUID]) -> [String] { uuids.map { $0.uuidString }.sorted() }

        let mArr: [[String: Any]] = members.sorted { $0.id.uuidString < $1.id.uuidString }.map {
            ["id": $0.id.uuidString, "displayName": $0.displayName, "isDemo": $0.isDemo]
        }
        let cArr: [[String: Any]] = collections.sorted { $0.id.uuidString < $1.id.uuidString }.map { c in
            ["id": c.id.uuidString, "memberId": c.member?.id.uuidString ?? "", "name": c.name, "statusRaw": c.statusRaw]
        }
        let eArr: [[String: Any]] = encounters.sorted { $0.id.uuidString < $1.id.uuidString }.map { e in
            [
                "id": e.id.uuidString, "memberId": e.member?.id.uuidString ?? "",
                "dateEpoch": epoch(e.encounterDate), "hospital": s(e.hospital), "department": s(e.department),
                "kindRaw": e.kindRaw, "examItemsText": s(e.examItemsText), "diagnosisText": s(e.diagnosisText),
                "collectionId": e.collection?.id.uuidString ?? "",
            ]
        }
        var missingDiskCount = 0
        let dArr: [[String: Any]] = documents.sorted { $0.sha256 < $1.sha256 }.map { d in
            let fileData = store.data(for: d.storedFileName)
            let diskSHA = fileData.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "MISSING"
            if diskSHA == "MISSING" { missingDiskCount += 1 }
            return [
                "id": d.id.uuidString, "memberId": d.member?.id.uuidString ?? "",
                "encounterId": d.encounter?.id.uuidString ?? "", "title": d.title,
                "kindRaw": s(d.kindRaw), "dateEpoch": epoch(d.documentDate), "hospital": s(d.hospital),
                "sha256": d.sha256, "storedFileName": d.storedFileName,
                "diskSHA256": diskSHA, "isReady": d.isReady,
                "confirmedIndices": d.confirmedIndices.sorted(), "rejectedIndices": d.rejectedIndices.sorted(),
                "mimeType": d.mimeType,
            ]
        }
        let xArr: [[String: Any]] = expenses.sorted { $0.id.uuidString < $1.id.uuidString }.map { x in
            [
                "memberId": x.member?.id.uuidString ?? "", "encounterId": x.encounter?.id.uuidString ?? "",
                "documentSHA256": x.document?.sha256 ?? "", "totalCents": x.totalCents ?? 0,
                "selfPayCents": x.selfPayCents ?? 0, "statusRaw": x.statusRaw, "sourceType": x.sourceType,
                "isConfirmed": x.isConfirmed,
            ]
        }
        let obsArr: [[String: Any]] = observations.sorted { $0.id.uuidString < $1.id.uuidString }.map { o in
            [
                "memberId": o.member?.id.uuidString ?? "", "encounterId": o.encounter?.id.uuidString ?? "",
                "valueNumeric": o.valueNumeric ?? -999, "unit": s(o.unit), "isConfirmed": o.isConfirmed,
            ]
        }
        let medArr: [[String: Any]] = medications.sorted { $0.id.uuidString < $1.id.uuidString }.map { m in
            [
                "memberId": m.member?.id.uuidString ?? "", "encounterId": m.encounter?.id.uuidString ?? "",
                "drugName": m.drugName, "dosage": s(m.dosage), "isConfirmed": m.isConfirmed,
            ]
        }
        let root: [String: Any] = [
            "tag": tag,
            "counts": [
                "members": members.count, "encounters": encounters.count, "documents": documents.count,
                "expenses": expenses.count, "observations": observations.count, "medications": medications.count,
                "collections": collections.count, "missingDiskOriginals": missingDiskCount,
            ],
            "members": mArr, "collections": cArr, "encounters": eArr,
            "documents": dArr, "expenses": xArr, "observations": obsArr, "medications": medArr,
        ]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
        let outURL = dir.appendingPathComponent("summary_\(tag).json")
        try data.write(to: outURL, options: .atomic)
        print("[SUMMARY-DUMP] wrote \(outURL.path) bytes=\(data.count) docs=\(documents.count) missingDisk=\(missingDiskCount)")
        return outURL
    }
}
#endif
