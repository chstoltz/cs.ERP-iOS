import XCTest
@testable import CsKit

/// Dieselben Fälle wie LogicTest in cs.ERP (Android) – beide Apps müssen gleich rechnen.
final class LogicTests: XCTestCase {
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    override func setUp() {
        NSTimeZone.default = berlin
    }

    private func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = berlin
        return c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    private func appointment(_ id: Int, _ start: String, _ extra: [String: JSON] = [:]) -> JSON {
        var a: JSON = ["id": .number(Double(id)), "status": "confirmed", "subject": "Drucker", "start": .string(start), "assigned_to": 7]
        for (k, v) in extra { a[k] = v }
        return a
    }

    private func visit(_ extra: [String: JSON] = [:]) -> JSON {
        var base: [String: JSON] = ["end": "2026-12-14T11:30:00+01:00", "mine": true, "kind": "onsite", "lat": 50.9413, "lng": 6.9583,
                                    "location": "Musterweg 1, 50667 Köln"]
        for (k, v) in extra { base[k] = v }
        return appointment(1, "2026-12-14T10:00:00+01:00", base)
    }

    // MARK: JSON

    func testJsonReadsLikeOrgJson() throws {
        let j = try JSON(parsing: #"{"a":null,"n":5,"f":1.5,"b":true,"s":"x","o":{"k":"v"},"l":[{"id":1},2]}"#)
        XCTAssertEqual(j.str("a"), "")
        XCTAssertEqual(j.str("fehlt"), "")
        XCTAssertEqual(j.str("n"), "5")
        XCTAssertEqual(j.int("n"), 5)
        XCTAssertEqual(j.dbl("f"), 1.5)
        XCTAssertNil(j.dbl("a"))
        XCTAssertTrue(j.bool("b"))
        XCTAssertEqual(j.obj("o")?.str("k"), "v")
        XCTAssertNil(j.obj("s"))
        XCTAssertEqual(j.list("l").count, 1, "nur Objekte")
        XCTAssertEqual(json(("a", 1), ("b", nil), ("c", "x")).text, #"{"a":1,"c":"x"}"#)
        XCTAssertEqual(try JSON(parsing: j.text), j)
    }

    // MARK: Erinnerungen

    func testStaffRemindersUseServerTags() {
        let list = [
            appointment(1, "2026-12-15T09:00:00+01:00", ["customer_name": "Portal AG"]),
            appointment(2, "2026-12-15T14:30:00+01:00", ["customer_name": "Portal AG", "subject": "Router"]),
            appointment(3, "2026-12-15T16:00:00+01:00", ["assigned_to": 8]),
            appointment(4, "2026-12-15T17:00:00+01:00", ["status": "requested"]),
        ]
        let plan = Reminders.plan(list, customer: false, userId: 7, minutesBefore: 60, eveTime: "16:00")
        XCTAssertEqual(plan.map(\.tag), ["vortag-2026-12-15", "t1-2612150800-v", "t2-2612151330-v"])
        XCTAssertEqual(plan[0].at, at(2026, 12, 14, 16, 0))
        XCTAssertEqual(plan[0].title, "Morgen: 2 Termine")
        XCTAssertEqual(plan[0].body, "09:00 Portal AG: Drucker\n14:30 Portal AG: Router")
        XCTAssertEqual(plan[1].at, at(2026, 12, 15, 8, 0))
    }

    func testCustomerRemindersAndSwitches() {
        let list = [appointment(5, "2026-12-15T09:00:00+01:00")]
        XCTAssertEqual(Reminders.plan(list, customer: true, userId: 0, minutesBefore: 60, eveTime: "16:00").map(\.tag), ["t5-2612150800-t", "t5-2612150800-v"])
        XCTAssertEqual(Reminders.plan(list, customer: true, userId: 0, minutesBefore: 60, eveTime: "16:00").first?.until, at(2026, 12, 15, 0, 0), "„Morgen“ gilt nur bis Mitternacht")
        XCTAssertEqual(Reminders.plan(list, customer: true, userId: 0, minutesBefore: 60, eveTime: "").map(\.tag), ["t5-2612150800-v"])
        XCTAssertEqual(Reminders.plan(list, customer: true, userId: 0, minutesBefore: 0, eveTime: "16:00").map(\.tag), ["t5-2612150800-t"])
        XCTAssertTrue(Reminders.plan(list, customer: true, userId: 0, minutesBefore: 60, eveTime: "16:00", events: ["appointment_reminder": false]).isEmpty)
    }

    func testEveReminderKeepsWallClockAcrossDaylightSaving() {
        let plan = Reminders.plan([appointment(1, "2027-03-28T10:00:00+02:00")], customer: true, userId: 0, minutesBefore: 0, eveTime: "16:00")
        XCTAssertEqual(plan.first?.at, at(2027, 3, 27, 16, 0))
    }

    // MARK: Ortsprüfung

    func testTargetsOnlyOwnOnsiteWithPosition() {
        func count(_ a: JSON, skip: Bool = false) -> Int { Geo.targets([a], beforeMinutes: 60) { _ in skip }.count }
        XCTAssertEqual(count(visit()), 1)
        XCTAssertEqual(count(visit(["mine": false])), 0)
        XCTAssertEqual(count(visit(["kind": "remote"])), 0)
        XCTAssertEqual(count(visit(["status": "requested"])), 0)
        XCTAssertEqual(count(visit(["lat": nil])), 0)
        XCTAssertEqual(count(visit(), skip: true), 0, "zurückgenommen: nicht noch einmal")
        let t = Geo.targets([visit()], beforeMinutes: 60) { _ in false }[0]
        XCTAssertFalse(t.active(at(2026, 12, 14, 8, 59)))
        XCTAssertTrue(t.active(at(2026, 12, 14, 9, 0)))
        XCTAssertFalse(t.active(at(2026, 12, 14, 13, 30)))
    }

    func testDistance() {
        XCTAssertEqual(Geo.distance(50.9413, 6.9583, 50.9413, 6.9583), 0, accuracy: 0.01)
        XCTAssertEqual(Geo.distance(50.0, 7.0, 50.001, 7.0), 111.2, accuracy: 0.5)
    }

    func testArrivalNeedsDwellAndCountsFromFirstFix() {
        let t0 = Date(timeIntervalSince1970: 0)
        let d = ArrivalDetector(radius: 150, dwell: 120)
        d.fix(at: t0, distance: 900, accuracy: 10)
        XCTAssertNil(d.arrivedAt(t0 + 300))
        d.fix(at: t0 + 10, distance: 120, accuracy: 10)
        d.fix(at: t0 + 60, distance: 160, accuracy: 30)                       // Messfehler am Rand
        XCTAssertNil(d.arrivedAt(t0 + 100))
        XCTAssertEqual(d.arrivedAt(t0 + 130), t0 + 10, "ohne weiteres Signal im Gebäude")
    }

    func testDrivingPastDoesNotCheckIn() {
        let t0 = Date(timeIntervalSince1970: 0)
        let d = ArrivalDetector(radius: 150, dwell: 120)
        d.fix(at: t0, distance: 100, accuracy: 10)
        d.fix(at: t0 + 20, distance: 400, accuracy: 10)
        XCTAssertNil(d.arrivedAt(t0 + 500))
        d.fix(at: t0 + 30, distance: 50, accuracy: 500)                       // viel zu ungenau
        XCTAssertNil(d.arrivedAt(t0 + 500))
    }

    func testCoarseFixesNearTheEdgeDoNotCheckIn() {
        let t0 = Date(timeIntervalSince1970: 0)
        let d = ArrivalDetector(radius: 150, dwell: 120)
        d.fix(at: t0, distance: 140, accuracy: 90)                             // WLAN-Ortung: könnte auch 230 m weg sein
        XCTAssertNil(d.arrivedAt(t0 + 300))
        d.fix(at: t0 + 10, distance: 130, accuracy: 30)                        // genau genug: 130 + 15 ≤ 150
        XCTAssertEqual(d.arrivedAt(t0 + 200), t0 + 10)
        let edge = ArrivalDetector(radius: 150, dwell: 120)
        edge.fix(at: t0, distance: 145, accuracy: 20)
        XCTAssertNil(edge.arrivedAt(t0 + 300), "Messungenauigkeit reicht über den Rand")
    }

    func testApproachSwitchesWithHysteresis() {
        XCTAssertTrue(Geo.approach(distance: nil, running: false))
        XCTAssertFalse(Geo.approach(distance: 4_000, running: false))
        XCTAssertTrue(Geo.approach(distance: 4_000, running: true))
        XCTAssertTrue(Geo.approach(distance: 2_500, running: false))
        XCTAssertFalse(Geo.approach(distance: 7_000, running: true))
    }

    func testLeavingReportsOnce() {
        let t0 = Date(timeIntervalSince1970: 0)
        let l = LeaveDetector(radius: 150, wasInside: true)
        XCTAssertFalse(l.fix(at: t0, distance: 20, accuracy: 10))
        XCTAssertFalse(l.fix(at: t0 + 10, distance: 600, accuracy: 10))
        XCTAssertTrue(l.fix(at: t0 + 140, distance: 900, accuracy: 10))
        XCTAssertEqual(l.leftAt, t0 + 10)
        XCTAssertFalse(l.fix(at: t0 + 200, distance: 900, accuracy: 10))
        let elsewhere = LeaveDetector(radius: 150, wasInside: false)          // von Hand woanders eingecheckt
        _ = elsewhere.fix(at: t0, distance: 900, accuracy: 10)
        XCTAssertFalse(elsewhere.fix(at: t0 + 200, distance: 900, accuracy: 10))
    }

    // MARK: Live-Anfahrt

    func testLiveLocationOnlyOnTheWayToOwnOnsiteVisit() {
        func count(_ a: JSON, ended: Bool = false) -> Int { Geo.tracks([a], beforeMinutes: 15) { _ in ended }.count }
        XCTAssertEqual(count(visit()), 1)
        XCTAssertEqual(count(visit(["lat": nil])), 1, "ohne Koordinaten: Ziel bestimmt der Server")
        XCTAssertEqual(count(visit(["mine": false])), 0)
        XCTAssertEqual(count(visit(["kind": "phone"])), 0)
        XCTAssertEqual(count(visit(["status": "cancelled"])), 0)
        XCTAssertEqual(count(visit(["location": ""])), 0)
        XCTAssertEqual(count(visit(["checkin_at": "2026-12-14T09:55:00+01:00"])), 0, "eingecheckt: sofort Schluss")
        XCTAssertEqual(count(visit(), ended: true), 0, "Server hat abgewunken")
        let t = Geo.tracks([visit()], beforeMinutes: 15) { _ in false }[0]
        XCTAssertFalse(t.active(at(2026, 12, 14, 9, 44)))
        XCTAssertTrue(t.active(at(2026, 12, 14, 9, 45)))
        XCTAssertTrue(t.active(at(2026, 12, 14, 11, 29)))
        XCTAssertFalse(t.active(at(2026, 12, 14, 11, 30)), "längstens bis zum geplanten Ende")
        let pending = Outgoing(id: 1, key: "k", method: "POST", path: "/api/v1/termine/1/einchecken",
                               body: ["at": "2026-12-14T09:58:00+01:00", "source": "manual"], title: "", ref: "checkin:1")
        XCTAssertEqual(Geo.tracks([Assignments.overlay(visit(), [pending])], beforeMinutes: 15) { _ in false }.count, 0)
    }

    func testPositionIsSentSparingly() {
        XCTAssertTrue(Geo.sendPosition(sinceLastMs: 0, movedMeters: nil), "erste Position sofort")
        XCTAssertFalse(Geo.sendPosition(sinceLastMs: 5_000, movedMeters: 500))
        XCTAssertFalse(Geo.sendPosition(sinceLastMs: 15_000, movedMeters: 40))
        XCTAssertTrue(Geo.sendPosition(sinceLastMs: 15_000, movedMeters: 400), "deutlich bewegt")
        XCTAssertTrue(Geo.sendPosition(sinceLastMs: 30_000, movedMeters: 0), "spätestens nach 30 s")
    }

    func testCheckInResponseUpdatesCachedAssignment() {
        let list: JSON = ["data": [visit()]]
        let merged = Assignments.merge(list, ["id": 1, "checkin_at": "2026-12-14T10:01:00+01:00", "checkin_source": "manual"])
        XCTAssertEqual(merged?.list("data").first?.str("checkin_at"), "2026-12-14T10:01:00+01:00")
        XCTAssertEqual(merged?.list("data").first?.dbl("lat"), 50.9413, "Ort bleibt")
        XCTAssertNil(Assignments.merge(list, ["id": 2, "checkin_at": "x"]))
        XCTAssertEqual(Geo.tracks(merged!.list("data"), beforeMinutes: 15) { _ in false }.count, 0)
    }

    func testMapFitsTechnicianAndTarget() {
        let p = MapMath.project(0, 0, zoom: 1)
        XCTAssertEqual(p.x, 256, accuracy: 0.001)
        XCTAssertEqual(p.y, 256, accuracy: 0.001)
        let koeln = (50.9413, 6.9583), near = (50.95, 6.97), far = (50.73, 7.10)
        let zNear = MapMath.fit([koeln, near], width: 400, height: 320, padding: 48)
        let zFar = MapMath.fit([koeln, far], width: 400, height: 320, padding: 48)
        XCTAssertGreaterThan(zNear, zFar)
        XCTAssertTrue((9...11).contains(zFar))
        XCTAssertEqual(MapMath.fit([koeln], width: 400, height: 320, padding: 48), 15)
        let tiles = MapMath.tiles(left: 256 * 10 + 100, top: 256 * 20 + 100, width: 400, height: 320, zoom: 12)
        XCTAssertEqual(tiles.map { "\($0.x)/\($0.y)" }, ["10/20", "10/21", "11/20", "11/21"])
        XCTAssertEqual(MapMath.metersPerPixel(lat: 0, zoom: 12), 38.2, accuracy: 0.1)
    }

    func testLiveTexts() {
        XCTAssertEqual(LiveText.duration(60), "Gleich da")
        XCTAssertEqual(LiveText.duration(91), "ca. 2 Min.")
        XCTAssertEqual(LiveText.duration(600), "ca. 10 Min.")
        XCTAssertEqual(LiveText.duration(3900), "ca. 1 Std. 5 Min.")
        XCTAssertEqual(LiveText.km(7.5), "7,5 km")
        XCTAssertEqual(LiveText.km(0.87), "850 m")
    }

    // MARK: Offline

    private func pending(_ ref: String, _ body: JSON, error: String? = nil) -> Outgoing {
        Outgoing(id: 1, key: "k", method: "POST", path: "/x", body: body, title: "t", ref: ref, error: error)
    }

    func testOverlayShowsPendingCheckIn() {
        let a = visit(["checkin_at": nil])
        XCTAssertEqual(Assignments.overlay(a, [pending("checkin:1", ["at": "2026-12-14T10:02:00+01:00", "source": "geofence"])]).str("checkin_at"), "2026-12-14T10:02:00+01:00")
        XCTAssertEqual(a.str("checkin_at"), "")
        XCTAssertEqual(Assignments.overlay(a, [pending("checkin:2", ["at": "x"])]).str("checkin_at"), "")
        XCTAssertEqual(Assignments.overlay(a, [pending("checkin:1", ["at": "x"], error: "abgelehnt")]).str("checkin_at"), "")
        XCTAssertEqual(Assignments.overlay(a, [pending("checkin:1", ["at": "x"]), pending("undo:1", [:])]).str("checkin_at"), "")
    }

    func testTimestampsCarryOffset() {
        XCTAssertEqual(Time.iso(at(2026, 12, 14, 10, 0).addingTimeInterval(0.123)), "2026-12-14T10:00:00+01:00")
        XCTAssertEqual(Time.parse("2026-12-14T10:00:00+01:00"), at(2026, 12, 14, 10, 0))
        XCTAssertNil(Time.parse(""))
    }

    // MARK: Einrichtung

    func testServerAddress() {
        XCTAssertEqual(Api.normalizeServer(" ERP.firma.example/ "), "https://erp.firma.example")
        XCTAssertEqual(Api.normalizeServer("http://erp.firma.example/login"), "https://erp.firma.example")
        XCTAssertEqual(Api.normalizeServer("https://erp.firma.example:8443"), "https://erp.firma.example:8443")
        XCTAssertNil(Api.normalizeServer("firma"))
        XCTAssertNil(Api.normalizeServer("erp.firma.example@böse.example"))
        XCTAssertNil(Api.normalizeServer(""))
        XCTAssertEqual(Api.normalizeServer("http://127.0.0.1:8080"), "https://127.0.0.1:8080")
        XCTAssertEqual(Api.normalizeServer("http://127.0.0.1:8080", debug: true), "http://127.0.0.1:8080")
    }

    func testQrPayload() {
        XCTAssertEqual(QrPayload.parse(#"{"app":"erpel","v":2,"server":"https://erp.firma.example","code":"abc"}"#), .pair(server: "https://erp.firma.example", code: "abc"))
        guard case .invalid = QrPayload.parse(#"{"app":"erpel","v":1,"token":"erpel_x"}"#) else { return XCTFail("API-Token") }
        guard case .invalid = QrPayload.parse("https://example.com") else { return XCTFail("fremder Code") }
    }

    func testMultipartCarriesFieldsAndFiles() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("foto.jpg")
        try Data(repeating: 7, count: 20).write(to: file)
        let d = try Api.multipart(["subject": "Süße Prüfung"], files: [Upload(file)], boundary: "b")
        let text = String(decoding: d, as: UTF8.self)
        XCTAssertTrue(text.contains(#"name="files[]"; filename="foto.jpg""#))
        XCTAssertTrue(text.contains("Content-Type: image/jpeg"))
        XCTAssertTrue(text.contains("Süße Prüfung"))
    }

    // MARK: Formate

    func testFormats() {
        let today = at(2026, 12, 14, 12, 0)
        XCTAssertEqual(Fmt.day(at(2026, 12, 15, 9, 0), today: today), "Morgen")
        XCTAssertEqual(Fmt.day(at(2026, 12, 14, 9, 0), today: today), "Heute")
        XCTAssertEqual(Fmt.isoDate("2026-12-14"), "14.12.2026")
        XCTAssertEqual([15, 60, 90].map(Fmt.minutes), ["15 Min.", "1 Std.", "1 Std. 30 Min."])
        XCTAssertEqual(Fmt.isoDate(""), "")
        XCTAssertEqual(Fmt.range(at(2026, 12, 14, 9, 0), at(2026, 12, 14, 10, 30)), "09:00 – 10:30 Uhr")
        XCTAssertEqual(Fmt.stamp(at(2026, 12, 13, 10, 42), today: today), "13.12. 10:42")
        let money = Fmt.money(123450).replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(money, "1.234,50 €")
        XCTAssertEqual(Labels.appointment("confirmed"), "Bestätigt")
    }

    func testIntervalFollowsDistance() {
        XCTAssertEqual(Geo.interval(distance: nil, onlyLeaving: false), 15)
        XCTAssertEqual(Geo.interval(distance: 30_000, onlyLeaving: false), 180)
        XCTAssertEqual(Geo.interval(distance: 8_000, onlyLeaving: false), 60)
        XCTAssertEqual(Geo.interval(distance: 2_000, onlyLeaving: false), 20)
        XCTAssertEqual(Geo.interval(distance: 300, onlyLeaving: false), 10)
        XCTAssertEqual(Geo.interval(distance: 100, onlyLeaving: true), 180)
        XCTAssertEqual(Geo.interval(distance: 400, onlyLeaving: true), 30)
    }

    // MARK: Apple Watch

    private func visit(_ id: Int, _ start: Date, status: String = "confirmed", checkin: String = "", checkout: String = "", source: String = "") -> JSON {
        json(("id", .number(Double(id))), ("start", .string(Time.iso(start))), ("end", .string(Time.iso(start.addingTimeInterval(3600)))),
             ("customer_name", "Muster GmbH"), ("subject", "Drucker"), ("status", .string(status)), ("checkin_at", checkin.isEmpty ? nil : .string(checkin)),
             ("checkout_at", checkout.isEmpty ? nil : .string(checkout)), ("checkin_source", source.isEmpty ? nil : .string(source)), ("internal_note", "geheim"))
    }

    func testWatchGroupsLikeTheAssignmentPage() {
        let now = at(2026, 12, 15, 12, 0)
        let rows = [visit(1, at(2026, 12, 15, 9, 0), checkin: "2026-12-15T09:02:00+01:00"),
                    visit(2, at(2026, 12, 15, 14, 0)),
                    visit(3, at(2026, 12, 16, 8, 0)),
                    visit(4, at(2026, 12, 15, 7, 0), status: "done", checkin: "x", checkout: "y")]
        let g = Assignments.groups(rows, now: now)
        XCTAssertEqual(g.map(\.0), ["Läuft", "Heute", "Morgen", "Erledigt"])
        XCTAssertEqual(g.map { $0.1.map { $0.int("id") } }, [[1], [2], [3], [4]])
        XCTAssertEqual(Assignments.groups([rows[2]], now: now).map(\.0), ["Morgen"])
        XCTAssertTrue(Assignments.canCheckIn(rows[1], now: now))
        XCTAssertFalse(Assignments.canCheckIn(rows[2], now: now), "morgen noch nicht")
        XCTAssertTrue(Assignments.canCheckOut(rows[0]))
        XCTAssertFalse(Assignments.canUndo(rows[0]), "nur automatisches Einchecken")
        XCTAssertTrue(Assignments.canUndo(visit(5, now, checkin: "x", source: "geofence")))
    }

    func testWatchSnapshotCarriesOnlyWhatTheWatchNeeds() {
        let now = at(2026, 12, 15, 12, 0)
        let s = WatchSnapshot.staff(name: "Tina", write: true, rows: [visit(2, at(2026, 12, 15, 14, 0)), visit(1, at(2026, 12, 15, 9, 0)),
                                                                     visit(9, now, status: "cancelled")], pending: 1, at: now)
        XCTAssertEqual(s.items.map { $0.int("id") }, [1, 2], "sortiert, ohne abgesagte")
        XCTAssertEqual(s.items[0]["internal_note"], .null, "nur die nötigen Felder")
        let back = WatchSnapshot(data: s.json.data())
        XCTAssertEqual(back, s)
        XCTAssertEqual(back?.item(2)?.str("subject"), "Drucker")
        XCTAssertNil(WatchSnapshot(data: Data("kein json".utf8)))

        let c = WatchSnapshot.customer(name: "Kunde", rows: [visit(1, at(2026, 12, 14, 9, 0)), visit(2, at(2026, 12, 18, 9, 0)),
                                                             visit(3, at(2026, 12, 16, 9, 0)), visit(4, at(2026, 12, 17, 9, 0), status: "requested")], at: now)
        XCTAssertEqual(c.items.map { $0.int("id") }, [3, 2], "nur künftige, bestätigte")
        XCTAssertEqual(c.role, .customer)
    }

    func testWatchMessages() {
        let r = WatchRequest(message: WatchRequest(.checkOut, id: 7, notes: "Toner getauscht").message)
        XCTAssertEqual(r, WatchRequest(.checkOut, id: 7, notes: "Toner getauscht"))
        XCTAssertEqual(WatchRequest(message: ["action": "unbekannt"]).action, .refresh)
        let reply = WatchReply(message: WatchReply(ok: true, text: "ok", snapshot: .signedOut).message)
        XCTAssertEqual(reply.snapshot?.role, WatchSnapshot.Role.none)
        XCTAssertEqual(WatchReply.from(.queued, done: "x").text, "Vorgemerkt – wird gesendet, sobald das iPhone online ist.")
        XCTAssertEqual(WatchReply.from(.rejected(message: "Schon eingecheckt", field: ""), done: "x"), WatchReply(ok: false, text: "Schon eingecheckt"))
    }

    func testWatchPairsWithOneTimeCodeOnly() {
        XCTAssertEqual(WatchRequest(message: WatchRequest(.pair).message).action, .pair)
        let reply = WatchReply(message: WatchReply(ok: true, server: "https://erp.firma.test", code: "einmal", kind: "staff").message)
        XCTAssertEqual([reply.server, reply.code, reply.kind], ["https://erp.firma.test", "einmal", "staff"])
        XCTAssertNil(WatchReply(ok: true).message["code"], "ohne Code keine Zugangsdaten in der Nachricht")
    }

    func testWatchQueuesLikeThePhone() {
        let now = at(2026, 12, 15, 9, 5)
        let inn = WatchRequest(.checkIn, id: 7).outgoing(title: "Muster – Drucker", at: now)!
        XCTAssertEqual([inn.method, inn.path, inn.ref, inn.body.str("source")], ["POST", "/api/v1/termine/7/einchecken", "checkin:7", "manual"])
        let out = WatchRequest(.checkOut, id: 7, notes: " Toner getauscht ").outgoing(title: "x", at: now)!
        XCTAssertEqual([out.path, out.body.str("notes")], ["/api/v1/termine/7/auschecken", "Toner getauscht"])
        XCTAssertEqual(WatchRequest(.undo, id: 7).outgoing(title: "x")?.path, "/api/v1/termine/7/einchecken/zuruecknehmen")
        XCTAssertNil(WatchRequest(.refresh).outgoing(title: "x"))
        XCTAssertNotEqual(inn.key, out.key, "eigener Idempotency-Key je Änderung")

        // Eigene Übersicht der Uhr: Warteschlange eingerechnet, Schreibrecht aus dem Konto
        let boot = json(("user", json(("name", "Tina"))), ("scopes", json(("termine", "write"))))
        let s = WatchSnapshot.direct(customer: false, boot: boot, rows: [visit(7, at(2026, 12, 15, 9, 0))], queue: [inn], offline: true, at: now)
        XCTAssertEqual([s.name, s.write ? "w" : "r"], ["Tina", "w"])
        XCTAssertTrue(s.item(7)!.running, "vorgemerktes Einchecken sichtbar")
        XCTAssertEqual([s.pending, s.offline ? 1 : 0], [1, 1])
        let readOnly = WatchSnapshot.direct(customer: false, boot: json(("scopes", json(("termine", "read")))), rows: [], queue: [], offline: false)
        XCTAssertFalse(readOnly.write, "Praktikanten nur lesen")
        XCTAssertEqual(WatchSnapshot.direct(customer: true, boot: boot, rows: [], queue: [], offline: false).role, .customer)
    }

    func testNextVisitForWidget() throws {
        let now = Time.parse("2026-12-15T10:00:00+01:00")!
        func a(_ id: Int, _ start: String, _ end: String, user: Int = 7) -> JSON {
            json(("id", .number(Double(id))), ("status", "confirmed"), ("assigned_to", .number(Double(user))), ("start", .string(start)), ("end", .string(end)),
                 ("subject", .string("Termin \(id)")), ("customer_name", "Kanzlei"), ("location", "Weg 1"))
        }
        let rows = [a(1, "2026-12-15T08:00:00+01:00", "2026-12-15T09:00:00+01:00"), a(2, "2026-12-15T14:00:00+01:00", "2026-12-15T15:00:00+01:00"),
                    a(3, "2026-12-15T11:00:00+01:00", "2026-12-15T12:00:00+01:00", user: 8), a(4, "2026-12-15T12:00:00+01:00", "2026-12-15T13:00:00+01:00")]
        let list = NextVisit.upcoming(rows, customer: false, userId: 7, now: now)
        XCTAssertEqual(list.map(\.id), [4, 2])
        XCTAssertEqual(list[0].place, "Kanzlei · Weg 1")
        XCTAssertEqual(NextVisit.current(list, at: Time.parse("2026-12-15T13:30:00+01:00")!)?.id, 2, "nach dem Ende rückt der nächste nach")
        XCTAssertEqual(NextVisit.upcoming(rows, customer: true, userId: 0, now: now).first?.id, 3)
        XCTAssertEqual(NextVisit.decode(NextVisit.encode(list)), list)
        XCTAssertEqual(NextVisit.decode("kaputt"), [])
    }

    // MARK: Ablage, Ladesäulen, Teilen, Uhr

    func testAblageItemsAndPaths() throws {
        let r = try JSON(parsing: #"{"data":{"self":{"ref":"kunde:4","parent":"kunden","name":"Muster GmbH (K-4)","folder":true,"write":true},"items":[{"ref":"ordner:9","parent":"kunde:4","name":"Verträge","folder":true,"write":true,"size":null},{"ref":"datei:12","parent":"kunde:4","name":"plan.pdf","folder":false,"size":2048,"mime":"application/pdf","modified":"2026-12-20T10:00:00Z","version":"3"}]}}"#)
        let (me, items) = AblageItem.page(r)
        XCTAssertEqual(me?.ref, "kunde:4")
        XCTAssertTrue(me?.acceptsFiles == true)
        XCTAssertEqual(items.count, 2)
        XCTAssertNil(items[0].size)
        XCTAssertNil(items[0].downloadPath)
        XCTAssertEqual(items[1].downloadPath, "/api/v1/app/ablage/datei/12")
        XCTAssertEqual(items[1].size, 2048)
        XCTAssertEqual(items[1].version, "3")
        XCTAssertFalse(AblageItem(ref: "kunden", parent: "wurzel", name: "Kund:innen", folder: true, write: true).acceptsFiles)
        XCTAssertEqual(AblageItem.listPath("kunden", query: " Mu "), "/api/v1/app/ablage?ref=kunden&q=Mu")
        XCTAssertEqual(AblageItem.listPath("ordner:9", query: "x"), "/api/v1/app/ablage?ref=ordner%3A9")
    }

    func testChargingTexts() {
        let st: JSON = ["betreiber": "Stadtwerke", "adresse": "Markt 2", "entfernung_m": 180, "max_kw": 50.0, "frei": 1, "punkte": 2]
        XCTAssertEqual(Charging.label(st), "Stadtwerke, Markt 2")
        XCTAssertEqual(Charging.details(st), "180 m · bis 50 kW · 1 von 2 frei")
        XCTAssertEqual(Charging.details(["entfernung_m": 90]), "90 m")
        XCTAssertTrue(Charging.urgent(["laden_empfohlen": true]))
        XCTAssertFalse(Charging.urgent(["sinnvoll": false]))
    }

    func testShareAndDepartText() {
        let a = appointment(3, "2026-12-21T09:00:00+01:00", ["end": "2026-12-21T10:30:00+01:00", "customer_name": "Muster GmbH", "location": "Hauptstraße 1",
                                                              "message": "intern: Schlüssel", "depart_at": "2026-12-21T08:35:00+01:00", "travel_minutes": 15])
        XCTAssertTrue(a.shareText.contains("Drucker") && a.shareText.contains("Muster GmbH") && a.shareText.contains("Hauptstraße 1"))
        XCTAssertFalse(a.shareText.contains("intern"))
        XCTAssertTrue(a.departText.hasPrefix("Losfahren um 08:35 Uhr") || a.departText.hasPrefix("Losfahren um 8:35 Uhr"), a.departText)
        var running = a
        running["checkin_at"] = "2026-12-21T09:01:00+01:00"
        XCTAssertEqual(running.departText, "")
    }

    func testWatchLateAndVehicle() throws {
        let late = WatchRequest(.late, id: 5, minutes: 15)
        let o = try XCTUnwrap(late.outgoing(title: "Muster – Drucker"))
        XCTAssertEqual(o.path, "/api/v1/termine/5/verspaetung")
        XCTAssertEqual(o.body.int("minutes"), 15)
        XCTAssertNil(WatchRequest(.late, id: 5).outgoing(title: "x"))
        XCTAssertEqual(WatchRequest(message: late.message), late)
        let v: JSON = ["marke": "Renault", "modell": "Renault 5", "bild": ["shapes": []],
                       "status": ["soc": 64, "reichweite_km": 210, "laedt": false, "kennzeichen": "EU-X 1", "ort": ["lat": 50.0, "lon": 6.0]]]
        let s = WatchSnapshot.staff(name: "A", write: true, rows: [appointment(1, "2026-12-21T09:00:00+01:00")], vehicle: v)
        XCTAssertEqual(s.vehicle?.int("soc"), 64)
        XCTAssertTrue(s.vehicle?["bild"].isNull ?? false)
        XCTAssertTrue(s.vehicle?["kennzeichen"].isNull ?? false)
        XCTAssertTrue(s.vehicle?["ort"].isNull ?? false)
        let back = WatchSnapshot(json: s.json)
        XCTAssertEqual(back.vehicle?.str("modell"), "Renault 5")
        XCTAssertEqual(back.vehicle?.int("reichweite_km"), 210)
        XCTAssertEqual(back.next(after: at(2026, 12, 21, 8, 0))?.int("id"), 1)
    }

    func testMultipartFieldName() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("cs-erp-test.txt")
        try Data("hallo".utf8).write(to: f)
        let d = try Api.multipart(["ref": "posteingang"], files: [Upload(f)], boundary: "b", field: "file")
        let text = String(decoding: d, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"file\"; filename=\"cs-erp-test.txt\""))
        XCTAssertTrue(text.contains("name=\"ref\"\r\n\r\nposteingang"))
    }

    func testServerRef() {
        let r = ServerRef("/einkauf/suche?quelle=2&q=usb%20kabel+5m&seite=3#x")
        XCTAssertEqual(r.path, "/einkauf/suche")
        XCTAssertEqual(r.parts, ["einkauf", "suche"])
        XCTAssertEqual(r.query, ["quelle": "2", "q": "usb kabel 5m", "seite": "3"])
        XCTAssertEqual(ServerRef.build("/einkauf", ["q": "a&b ä", "a": "1"]), "/einkauf?a=1&q=a%26b%20%C3%A4")
        XCTAssertEqual(ServerRef.build("/einkauf", [:]), "/einkauf")
        XCTAssertEqual(ServerRef(""), ServerRef("#x"))
    }
}
