import XCTest
@testable import MobiRowerCore

final class CSVExporterTests: XCTestCase {
    func testHeaderIsStableAndCarriesUnits() {
        XCTAssertEqual(
            RowingCSV.header,
            "session_id,recorded_at_utc,elapsed_s,duration_s,cadence_spm,strokes,distance_m,pace_s_per_500m,speed_mps,power_w,kcal,heart_rate_bpm"
        )
    }

    func testExportHasOneRowPerSampleWithMatchingColumns() {
        let session = RowingSession(id: UUID(), startedAt: Date(timeIntervalSince1970: 1_800_000_000), deviceName: "MRH")
        let samples = Fixtures.samples.enumerated().map { i, s in
            StoredRowingSample(id: Int64(i + 1), sessionID: session.id,
                               recordedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)),
                               elapsedS: Double(i), sample: s)
        }
        let csv = RowingCSV.export(session: session, samples: samples)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertTrue(lines.last == "")
        let nonEmpty = lines.dropLast()
        XCTAssertEqual(nonEmpty.count, 5)
        for line in nonEmpty {
            XCTAssertEqual(line.split(separator: ",", omittingEmptySubsequences: false).count, 12)
        }
        XCTAssertTrue(nonEmpty[1].hasPrefix(session.id.uuidString + ","))
        XCTAssertTrue(nonEmpty[1].contains(",28.0,18,64,290,1.72,14,3,"))
        XCTAssertTrue(nonEmpty[1].hasSuffix(","))   // no HR in Gate 2 -> empty column
        XCTAssertTrue(nonEmpty[1].hasSuffix(","))
    }

    func testCSVEscaping() {
        XCTAssertEqual(RowingCSV.escape("plain"), "plain")
        XCTAssertEqual(RowingCSV.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(RowingCSV.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(RowingCSV.escape("a\nb"), "\"a\nb\"")
    }

    func testFileNameIsSafeAndEndsInCSV() {
        let session = RowingSession(id: UUID(), startedAt: Date(timeIntervalSince1970: 1_800_000_000), deviceName: "MRH")
        let name = RowingCSV.fileName(for: session)
        XCTAssertTrue(name.hasPrefix("mobirow-"))
        XCTAssertTrue(name.hasSuffix(".csv"))
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(" "))
    }
}
