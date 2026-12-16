import EditEngine
import Foundation
import XCTest

final class PhotoSortTests: XCTestCase {
    private struct StubPhoto {
        let id: UUID
        let filename: String
        let rating: Int
        let captureDate: Date?
        let fileTimestamp: Date?
        let importedAt: Date?

        init(
            id: UUID = UUID(),
            filename: String,
            rating: Int = 0,
            captureDate: Date? = nil,
            fileTimestamp: Date? = nil,
            importedAt: Date? = nil
        ) {
            self.id = id
            self.filename = filename
            self.rating = rating
            self.captureDate = captureDate
            self.fileTimestamp = fileTimestamp
            self.importedAt = importedAt
        }
    }

    private func sort(_ items: [StubPhoto], option: PhotoSortOption, direction: SortDirection) -> [StubPhoto] {
        PhotoSortEngine.sort(items, option: option, direction: direction) { item, index in
            PhotoSortKey(
                id: item.id,
                filename: item.filename,
                rating: item.rating,
                captureDate: item.captureDate,
                fileTimestamp: item.fileTimestamp,
                importedAt: item.importedAt,
                catalogIndex: index
            )
        }
    }

    func testDateSortUsesExifCaptureDateAndFallsBackToFileTimestamp() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let a = StubPhoto(filename: "B.CR3", captureDate: t2, fileTimestamp: t3) // EXIF t2 beats file t3
        let b = StubPhoto(filename: "A.CR3", captureDate: t2, fileTimestamp: t1) // Same EXIF t2, tie-break A < B
        let c = StubPhoto(filename: "C.CR3", captureDate: nil, fileTimestamp: t3) // Fallback to file t3
        let d = StubPhoto(filename: "D.CR3", captureDate: t1, fileTimestamp: nil)

        let asc = sort([a, b, c, d], option: .date, direction: .ascending)
        XCTAssertEqual(asc.map(\.filename), ["D.CR3", "A.CR3", "B.CR3", "C.CR3"])

        let desc = sort([a, b, c, d], option: .date, direction: .descending)
        XCTAssertEqual(desc.map(\.filename), ["C.CR3", "B.CR3", "A.CR3", "D.CR3"])
    }

    func testRatingSortUsesCaptureDateAndFilenameAsStableTieBreakers() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        let r5Early = StubPhoto(filename: "IMG_002.CR3", rating: 5, captureDate: t1)
        let r5Late = StubPhoto(filename: "IMG_001.CR3", rating: 5, captureDate: t2)
        let r3B = StubPhoto(filename: "IMG_010.CR3", rating: 3, captureDate: t1)
        let r3A = StubPhoto(filename: "IMG_003.CR3", rating: 3, captureDate: t1)
        let r0 = StubPhoto(filename: "IMG_000.CR3", rating: 0, captureDate: t2)

        let desc = sort([r0, r3B, r5Early, r3A, r5Late], option: .rating, direction: .descending)
        XCTAssertEqual(desc.map(\.filename), [
            "IMG_001.CR3", // rating 5, t2
            "IMG_002.CR3", // rating 5, t1
            "IMG_010.CR3", // rating 3, t1, natural compare descending ("010" > "003")
            "IMG_003.CR3", // rating 3, t1
            "IMG_000.CR3", // rating 0
        ])

        let asc = sort([r0, r3B, r5Early, r3A, r5Late], option: .rating, direction: .ascending)
        XCTAssertEqual(asc.map(\.filename), desc.reversed().map(\.filename))
    }

    func testImportedSortHandlesMissingAndEqualTimestampsViaCatalogIndex() {
        let imp1 = Date(timeIntervalSince1970: 1_750_000_100)
        let imp2 = Date(timeIntervalSince1970: 1_750_000_200)

        let legacy0 = StubPhoto(filename: "legacy_z.CR3", importedAt: nil)
        let legacy1 = StubPhoto(filename: "legacy_a.CR3", importedAt: nil)
        let batchA = StubPhoto(filename: "batch_z.CR3", importedAt: imp1)
        let batchB = StubPhoto(filename: "batch_a.CR3", importedAt: imp1)
        let newest = StubPhoto(filename: "newest.CR3", importedAt: imp2)

        let input = [legacy0, legacy1, batchA, batchB, newest]

        let asc = sort(input, option: .imported, direction: .ascending)
        XCTAssertEqual(asc.map(\.filename), [
            "legacy_z.CR3",
            "legacy_a.CR3",
            "batch_z.CR3",
            "batch_a.CR3",
            "newest.CR3",
        ])

        let desc = sort(input, option: .imported, direction: .descending)
        XCTAssertEqual(desc.map(\.filename), [
            "newest.CR3",
            "batch_a.CR3",
            "batch_z.CR3",
            "legacy_a.CR3",
            "legacy_z.CR3",
        ])
    }

    func testCombinedMinimumRatingFilterAndSortConsistency() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let items = [
            StubPhoto(filename: "P1.CR3", rating: 2, captureDate: t3, importedAt: t1),
            StubPhoto(filename: "P2.CR3", rating: 4, captureDate: t1, importedAt: t3),
            StubPhoto(filename: "P3.CR3", rating: 5, captureDate: t2, importedAt: t2),
        ]

        let filteredDateDesc = sort(items, option: .date, direction: .descending)
            .filter { $0.rating >= 4 }
        XCTAssertEqual(filteredDateDesc.map(\.filename), ["P3.CR3", "P2.CR3"])

        let filteredRatingAsc = sort(items, option: .rating, direction: .ascending)
            .filter { $0.rating >= 4 }
        XCTAssertEqual(filteredRatingAsc.map(\.filename), ["P2.CR3", "P3.CR3"])

        let filteredImportedAsc = sort(items, option: .imported, direction: .ascending)
            .filter { $0.rating >= 4 }
        XCTAssertEqual(filteredImportedAsc.map(\.filename), ["P3.CR3", "P2.CR3"])
    }

    func testLegacyCatalogRecordWithFlagAndWithoutImportedAtDecodesSafely() throws {
        let json = """
        {
          "version": 1,
          "updatedAt": "2025-12-01T10:00:00Z",
          "filterState": {
            "flagFilter": "Picked",
            "minimumRating": 2,
            "thumbnailSize": 200
          },
          "photos": [
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "originalPath": "/tmp/legacy.CR3",
              "filename": "legacy.CR3",
              "rating": 4,
              "flag": "pick"
            }
          ]
        }
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let doc = try decoder.decode(CatalogDocument.self, from: Data(json.utf8))

        XCTAssertEqual(doc.photos.count, 1)
        XCTAssertEqual(doc.photos[0].filename, "legacy.CR3")
        XCTAssertEqual(doc.photos[0].rating, 4)
        XCTAssertEqual(doc.photos[0].flag, .pick)
        XCTAssertNil(doc.photos[0].importedAt)

        // Round-trip preserves flag and nil importedAt without throwing
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(doc)
        let redecoded = try decoder.decode(CatalogDocument.self, from: encoded)
        XCTAssertEqual(redecoded.photos[0].flag, .pick)
        XCTAssertNil(redecoded.photos[0].importedAt)
    }

    func testRatingComparisonModeAtLeastExactAndClear() {
        var mode = RatingComparisonMode.atLeast
        XCTAssertEqual(mode.symbol, "≥")
        XCTAssertEqual(mode.tooltip, "At least (click to switch to =)")

        mode.toggle()
        XCTAssertEqual(mode, .exact)
        XCTAssertEqual(mode.symbol, "=")
        XCTAssertEqual(mode.tooltip, "Exactly (click to switch to ≥)")

        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)
        let t4 = Date(timeIntervalSince1970: 1_700_000_400)

        let items = [
            StubPhoto(filename: "R0.CR3", rating: 0, captureDate: t1),
            StubPhoto(filename: "R1.CR3", rating: 1, captureDate: t2),
            StubPhoto(filename: "R3.CR3", rating: 3, captureDate: t3),
            StubPhoto(filename: "R5.CR3", rating: 5, captureDate: t4),
        ]

        let sortedDesc = sort(items, option: .date, direction: .descending)

        // ≥ 1★ matches 5, 3, 1
        let atLeast1 = sortedDesc.filter { RatingComparisonMode.atLeast.matches(rating: $0.rating, threshold: 1) }
        XCTAssertEqual(atLeast1.map(\.filename), ["R5.CR3", "R3.CR3", "R1.CR3"])

        // = 1★ narrows strictly to 1
        let exact1 = sortedDesc.filter { RatingComparisonMode.exact.matches(rating: $0.rating, threshold: 1) }
        XCTAssertEqual(exact1.map(\.filename), ["R1.CR3"])

        // = 5★ matches only 5
        let exact5 = sortedDesc.filter { RatingComparisonMode.exact.matches(rating: $0.rating, threshold: 5) }
        XCTAssertEqual(exact5.map(\.filename), ["R5.CR3"])

        // Clear (threshold == 0) restores all items regardless of mode
        let clearedInExact = sortedDesc.filter { RatingComparisonMode.exact.matches(rating: $0.rating, threshold: 0) }
        XCTAssertEqual(clearedInExact.map(\.filename), ["R5.CR3", "R3.CR3", "R1.CR3", "R0.CR3"])
    }
}
