import Foundation
import PDFKit
import SwiftData
@testable import MedArchive

final class M20FixtureBundleToken: NSObject {}

enum M20Fixtures {
    struct Row: Sendable {
        let index: Int
        let fileName: String
        let marker: String
        let dateISO: String?
        let rawDateText: String
        let hospital: String?
        let rawHospital: String
        let department: String
        let m20Member: String
        let m20Destination: String
        let b20Member: String
        let b20Destination: String
        let byteCount: Int
        let sha256: String
    }

    @MainActor
    struct World {
        let container: ModelContainer
        let memberJia: FamilyMember
        let memberYi: FamilyMember?
        let eyeEncounter: Encounter
        let m20Docs: [MedicalDocument]
        let preLinkedDoc: MedicalDocument?
        let background40: [MedicalDocument]
    }

    static let rows: [Row] = loadRows()

    static func fixtureDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/M20", isDirectory: true)
    }

    static func pdfURL(_ index: Int) -> URL {
        let base = String(format: "M20-%02d", index)
        if let url = Bundle(for: M20FixtureBundleToken.self).url(forResource: base, withExtension: "pdf") {
            return url
        }
        return fixtureDirectory().appendingPathComponent("\(base).pdf")
    }

    static func expectedCSVText() throws -> String {
        let bundleURL = Bundle(for: M20FixtureBundleToken.self).url(forResource: "expected", withExtension: "csv")
        let url = bundleURL ?? fixtureDirectory().appendingPathComponent("expected.csv")
        var text = try String(contentsOf: url, encoding: .utf8)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private static func parseCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var cur = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if inQuotes, i + 1 < chars.count, chars[i + 1] == "\"" {
                    cur.append("\"")
                    i += 1
                } else {
                    inQuotes.toggle()
                }
            } else if c == ",", !inQuotes {
                fields.append(cur)
                cur = ""
            } else {
                cur.append(c)
            }
            i += 1
        }
        fields.append(cur)
        return fields
    }

    private static func loadRows() -> [Row] {
        let raw = (try? expectedCSVText()) ?? ""
        let lines = raw.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 21 else { return [] }
        return lines.dropFirst().prefix(20).compactMap { line in
            let f = parseCSVLine(line)
            guard f.count >= 11, let idx = Int(f[0].dropFirst(4).prefix(2)) else { return nil }
            return Row(
                index: idx, fileName: f[0], marker: f[1],
                dateISO: f[2] == "未注明" ? nil : f[2], rawDateText: f[2],
                hospital: f[3] == "信息待补" ? nil : f[3], rawHospital: f[3],
                department: f[4], m20Member: f[5], m20Destination: f[6],
                b20Member: f[7], b20Destination: f[8],
                byteCount: Int(f[9]) ?? -1, sha256: f[10]
            )
        }
    }

    static func pdfData(_ index: Int) throws -> Data {
        try Data(contentsOf: pdfURL(index))
    }

    static func pdfText(_ index: Int) -> String {
        guard let doc = PDFDocument(url: pdfURL(index)) else { return "" }
        return (1...max(doc.pageCount, 1)).compactMap { doc.page(at: $0 - 1)?.string }.joined(separator: "\n")
    }

    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LMA-V10-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    static func makeContainer(onDiskIn root: URL? = nil) throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let config: ModelConfiguration
        if let root {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            config = ModelConfiguration(schema: schema, url: root.appendingPathComponent("archive.sqlite"))
        } else {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        }
        let c = try ModelContainer(for: schema, configurations: [config])
        c.mainContext.autosaveEnabled = false
        return c
    }

    static func makeStore(in root: URL, name: String = "originals") -> DocumentStore {
        DocumentStore(originalsDirectory: root.appendingPathComponent(name, isDirectory: true))
    }

    @MainActor
    @discardableResult
    static func populateM20(
        container: ModelContainer,
        store: DocumentStore,
        includeYi: Bool = false,
        withBackground40: Bool = true,
        withPreLinkedInEye: Bool = true
    ) throws -> World {
        let context = container.mainContext
        let repo = ArchiveRepository(context: context, store: store)
        let jia = FamilyMember(displayName: "甲")
        context.insert(jia)
        var yi: FamilyMember?
        if includeYi {
            let y = FamilyMember(displayName: "乙")
            context.insert(y)
            yi = y
        }

        let eyeDate = ArchiveRepository.parseISODate("2026-03-18")
        let eye = Encounter(member: jia, encounterDate: eyeDate, hospital: "示例医院", department: "眼科", kind: .outpatient)
        context.insert(eye)

        var preLinked: MedicalDocument?
        if withPreLinkedInEye {
            let pl = try repo.ingest(data: Data("prelinked-eye-background-original".utf8), originalFileName: "预先关联眼底基线.txt", mimeType: "text/plain", member: jia)
            pl.documentDate = eyeDate
            pl.hospital = "示例医院"
            pl.isReady = true
            pl.encounter = eye
            preLinked = pl
        }

        var m20Docs: [MedicalDocument] = []
        for row in rows {
            let data = try pdfData(row.index)
            let doc = try repo.ingest(data: data, originalFileName: row.fileName, mimeType: "application/pdf", member: jia)
            doc.documentDate = row.dateISO.flatMap(ArchiveRepository.parseISODate)
            doc.hospital = row.hospital
            doc.ocrText = pdfText(row.index)
            doc.isReady = true
            doc.encounter = nil
            var cands: [ParsedCandidate] = []
            if let iso = row.dateISO { cands.append(ParsedCandidate(kind: .date, provider: "rules", dateString: iso)) }
            if let hosp = row.hospital { cands.append(ParsedCandidate(kind: .hospital, provider: "rules", hospital: hosp)) }
            cands.append(ParsedCandidate(
                kind: .observation, provider: "rules", name: row.marker == "血常规" ? "空腹血糖" : "参考读数\(row.index)",
                valueNumeric: Double(row.index), unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1
            ))
            try repo.saveCandidates(cands, on: doc)
            if row.index == 1 {
                doc.confirmedIndices = [cands.count - 1]
            } else if row.index == 2 {
                doc.rejectedIndices = [cands.count - 1]
            }
            m20Docs.append(doc)
        }

        var bg: [MedicalDocument] = []
        if withBackground40 {
            for i in 1...40 {
                let d = Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 86_400)
                let iso = d.medicalDateString
                let doc = try repo.ingest(data: Data("background-old-40-\(i)".utf8), originalFileName: "旧背景\(i).pdf", mimeType: "application/pdf", member: jia)
                doc.documentDate = d
                doc.hospital = "历史背景医院\(i)"
                doc.isReady = true
                doc.encounter = nil
                try repo.saveCandidates([
                    ParsedCandidate(kind: .date, provider: "rules", dateString: iso),
                    ParsedCandidate(kind: .hospital, provider: "rules", hospital: "历史背景医院\(i)"),
                ], on: doc)
                bg.append(doc)
            }
        }

        try context.save()
        return World(
            container: container,
            memberJia: jia, memberYi: yi, eyeEncounter: eye,
            m20Docs: m20Docs, preLinkedDoc: preLinked, background40: bg
        )
    }
}
