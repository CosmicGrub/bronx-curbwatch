import CarPlay
import Flutter
import MapKit
import UIKit

// MARK: - Shared store (mirrors android/.../auto/AutomotiveState.kt)

/// Channel `com.bronxcurbwatch/automotive`
///   Dart -> native : ping, updateNearbyCurbs{curbs,userLat,userLng}, updateSession{...}, drainPendingActions
///   native -> Dart : onParkHere{segmentId}, onRouteToCurb{segmentId}, onFlipSide{segmentId,oppositeSegmentId,mode},
///                    onDeparture{segmentId}, onCarConnected{connected,surface}
struct CarCurb {
    let segmentId: String
    let oppositeSegmentId: String?
    let title: String
    let subtitle: String
    let detail: String
    let lat: Double
    let lng: Double
    let distanceM: Double
    let verdict: String          // allowed | unsure | restricted | forbidden
    let sideName: String
    let oppositeSideName: String

    init?(_ m: [String: Any]) {
        guard let id = m["segmentId"] as? String,
              let lat = (m["lat"] as? NSNumber)?.doubleValue,
              let lng = (m["lng"] as? NSNumber)?.doubleValue else { return nil }
        segmentId = id
        oppositeSegmentId = m["oppositeSegmentId"] as? String
        title = m["title"] as? String ?? "Curb"
        subtitle = m["subtitle"] as? String ?? ""
        detail = m["detail"] as? String ?? ""
        self.lat = lat
        self.lng = lng
        distanceM = (m["distanceM"] as? NSNumber)?.doubleValue ?? 0
        verdict = m["verdict"] as? String ?? "restricted"
        sideName = m["sideName"] as? String ?? "Side A"
        oppositeSideName = m["oppositeSideName"] as? String ?? "Side B"
    }
}

struct CarSession {
    let segmentId: String
    let title: String
    let sideName: String
    let oppositeSideName: String
    let statusLine: String
    let lat: Double
    let lng: Double
    let expiresAtMs: Double?

    init?(_ m: [String: Any]) {
        if let active = m["active"] as? Bool, !active { return nil }
        guard let id = m["segmentId"] as? String else { return nil }
        segmentId = id
        title = m["title"] as? String ?? "Parked car"
        sideName = m["sideName"] as? String ?? "Side A"
        oppositeSideName = m["oppositeSideName"] as? String ?? "Side B"
        statusLine = m["statusLine"] as? String ?? ""
        lat = (m["lat"] as? NSNumber)?.doubleValue ?? 0
        lng = (m["lng"] as? NSNumber)?.doubleValue ?? 0
        expiresAtMs = (m["expiresAtMs"] as? NSNumber)?.doubleValue
    }
}

final class AutomotiveStore {
    static let shared = AutomotiveStore()

    private(set) var curbs: [CarCurb] = []
    private(set) var session: CarSession?
    private(set) var userLat: Double?
    private(set) var userLng: Double?
    var onChange: (() -> Void)?

    private var channel: FlutterMethodChannel?
    private let defaults = UserDefaults.standard
    private let kCurbs = "cw.curbs", kSession = "cw.session", kUser = "cw.user", kPending = "cw.pending"

    private init() {
        if let raw = defaults.array(forKey: kCurbs) as? [[String: Any]] { curbs = raw.compactMap(CarCurb.init) }
        if let raw = defaults.dictionary(forKey: kSession) { session = CarSession(raw) }
        if let u = defaults.dictionary(forKey: kUser) {
            userLat = (u["lat"] as? NSNumber)?.doubleValue
            userLng = (u["lng"] as? NSNumber)?.doubleValue
        }
    }

    /// Call once the Flutter engine exists (AppDelegate).
    func attach(messenger: FlutterBinaryMessenger) {
        let ch = FlutterMethodChannel(name: "com.bronxcurbwatch/automotive", binaryMessenger: messenger)
        channel = ch
        ch.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { return result(FlutterMethodNotImplemented) }
            let args = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "ping":
                result("ok")
            case "updateNearbyCurbs":
                let raw = (args["curbs"] as? [[String: Any]]) ?? []
                self.curbs = raw.compactMap(CarCurb.init)
                self.userLat = (args["userLat"] as? NSNumber)?.doubleValue
                self.userLng = (args["userLng"] as? NSNumber)?.doubleValue
                self.defaults.set(raw.map(Self.plistSafe), forKey: self.kCurbs)
                if let la = self.userLat, let ln = self.userLng { self.defaults.set(["lat": la, "lng": ln], forKey: self.kUser) }
                self.notify(); result(nil)
            case "updateSession":
                self.session = CarSession(args)
                if self.session == nil { self.defaults.removeObject(forKey: self.kSession) }
                else { self.defaults.set(Self.plistSafe(args), forKey: self.kSession) }
                self.notify(); result(nil)
            case "wipeLocalData":
                result(self.wipe())
            case "drainPendingActions":
                let pending = self.defaults.array(forKey: self.kPending) ?? []
                self.defaults.removeObject(forKey: self.kPending)
                result(pending)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    /// "Delete all my data": forget the cached curbs, the last map position, the parked session and the queued car actions
    /// (all of them carry locations). Returns true only when none of the four `cw.*` keys is left, so Dart can refuse to
    /// report success while data remains. (Before this existed the iOS handler answered "not implemented" and Dart read that
    /// as "nothing stored".)
    func wipe() -> Bool {
        curbs = []; session = nil; userLat = nil; userLng = nil
        let keys = [kCurbs, kSession, kUser, kPending]
        for k in keys { defaults.removeObject(forKey: k) }
        defaults.synchronize()
        let clean = keys.allSatisfy { defaults.object(forKey: $0) == nil }
        notify()
        return clean
    }

    /// Car -> Flutter, with a durable queue when Dart is not listening yet.
    func dispatch(_ method: String, _ args: [String: Any]) {
        guard let ch = channel else { enqueue(method, args); return }
        DispatchQueue.main.async {
            ch.invokeMethod(method, arguments: args) { [weak self] res in
                if res is FlutterError || (res as? NSObject) === (FlutterMethodNotImplemented as NSObject) {
                    self?.enqueue(method, args)
                }
            }
        }
    }

    func carConnected(_ connected: Bool) {
        dispatch("onCarConnected", ["connected": connected, "surface": "carPlay"])
    }

    private func enqueue(_ method: String, _ args: [String: Any]) {
        var q = (defaults.array(forKey: kPending) as? [[String: Any]]) ?? []
        q.append(["method": method, "args": Self.plistSafe(args)])
        if q.count > 50 { q.removeFirst(q.count - 50) }
        defaults.set(q, forKey: kPending)
    }

    private func notify() { DispatchQueue.main.async { self.onChange?() } }

    private static func plistSafe(_ d: [String: Any]) -> [String: Any] { d.filter { !($0.value is NSNull) } }
}

// MARK: - CarPlay scene (Parking category: POI + Information templates)

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPPointOfInterestTemplateDelegate {
  /// Glanceable list: at most five places on the CarPlay screen.
  private static let maxRows = 5

    private var interfaceController: CPInterfaceController?
    private var poiTemplate: CPPointOfInterestTemplate?
    private var selectedSegmentId: String?
    private let store = AutomotiveStore.shared

    // MARK: Scene lifecycle

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        store.onChange = { [weak self] in self?.refresh() }
        let t = CPPointOfInterestTemplate(title: "Bronx CurbWatch", pointsOfInterest: pois(), selectedIndex: NSNotFound)
        t.pointOfInterestDelegate = self
        configureBarButtons(t)
        poiTemplate = t
        interfaceController.setRootTemplate(t, animated: false, completion: nil)
        store.carConnected(true)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        store.onChange = nil
        self.interfaceController = nil
        poiTemplate = nil
        store.carConnected(false)
    }

    // MARK: POI delegate

    func pointOfInterestTemplate(_ pointOfInterestTemplate: CPPointOfInterestTemplate,
                                 didChangeMapRegion region: MKCoordinateRegion) {}

    func pointOfInterestTemplate(_ pointOfInterestTemplate: CPPointOfInterestTemplate,
                                 didSelectPointOfInterest pointOfInterest: CPPointOfInterest) {
        selectedSegmentId = pointOfInterest.userInfo as? String
    }

    // MARK: Build UI

    private func refresh() {
        guard let t = poiTemplate else { return }
        let list = pois()
        let idx = selectedSegmentId.flatMap { id in store.curbs.firstIndex { $0.segmentId == id } } ?? NSNotFound
        t.setPointsOfInterest(list, selectedIndex: idx)
        configureBarButtons(t)
    }

    private func pois() -> [CPPointOfInterest] {
        store.curbs.prefix(Self.maxRows).enumerated().map { i, c in
            let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lng)))
            item.name = c.title
            let poi = CPPointOfInterest(
                location: item, title: c.title,
                subtitle: "\(c.sideName) curb · \(Int(c.distanceM.rounded())) m",
                summary: c.detail.isEmpty ? c.subtitle : c.detail,
                detailTitle: label(for: c.verdict), detailSubtitle: "Other side: \(c.oppositeSideName)",
                detailSummary: c.detail, pinImage: pin(index: i + 1, verdict: c.verdict))
            poi.userInfo = c.segmentId
            poi.primaryButton = CPTextButton(title: "Park Here & Arm", textStyle: .confirm) { [weak self] _ in
                self?.store.dispatch("onParkHere", ["segmentId": c.segmentId])
                self?.alert("Armed: alerts set for \(c.title)")
            }
            poi.secondaryButton = CPTextButton(title: "Route to Curb", textStyle: .normal) { [weak self] _ in
                self?.store.dispatch("onRouteToCurb", ["segmentId": c.segmentId])
                item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
            }
            return poi
        }
    }

    private func configureBarButtons(_ t: CPPointOfInterestTemplate) {
        t.leadingNavigationBarButtons = [CPBarButton(title: "Flip Street Side ⇄") { [weak self] _ in self?.flipSelected() }]
        if let s = store.session {
            t.trailingNavigationBarButtons = [CPBarButton(title: "My car · \(s.sideName)") { [weak self] _ in self?.showSession() }]
        } else {
            t.trailingNavigationBarButtons = []
        }
    }

    private func flipSelected() {
        guard let t = poiTemplate else { return }
        let curbs = Array(store.curbs.prefix(Self.maxRows))
        let current = selectedSegmentId.flatMap { id in curbs.first { $0.segmentId == id } } ?? curbs.first
        guard let c = current else { return }
        var flipArgs: [String: Any] = ["segmentId": c.segmentId, "mode": "preview"]
        if let opp = c.oppositeSegmentId { flipArgs["oppositeSegmentId"] = opp }
        store.dispatch("onFlipSide", flipArgs)
        if let opp = c.oppositeSegmentId, let idx = curbs.firstIndex(where: { $0.segmentId == opp }) {
            selectedSegmentId = opp
            t.setPointsOfInterest(pois(), selectedIndex: idx)
        } else {
            alert("Switched to \(c.oppositeSideName) curb")
        }
    }

    private func showSession() {
        guard let s = store.session, let ic = interfaceController else { return }
        var items = [
            CPInformationItem(title: "Status", detail: s.statusLine.isEmpty ? "Monitoring" : s.statusLine),
            CPInformationItem(title: "Curb side", detail: "\(s.sideName)  (other side: \(s.oppositeSideName))"),
        ]
        if let ms = s.expiresAtMs {
            let f = DateFormatter(); f.timeStyle = .short
            items.append(CPInformationItem(title: "Move or re-pay by", detail: f.string(from: Date(timeIntervalSince1970: ms / 1000))))
        }
        let flip = CPTextButton(title: "[\(s.sideName)] \(s.oppositeSideName)  ⇄", textStyle: .confirm) { [weak self] _ in
            self?.store.dispatch("onFlipSide", ["segmentId": s.segmentId, "mode": "session"])
            self?.alert("Switched to \(s.oppositeSideName) curb")
        }
        let route = CPTextButton(title: "Route to Car", textStyle: .normal) { _ in
            let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: s.lat, longitude: s.lng)))
            item.name = s.title
            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
        }
        let leave = CPTextButton(title: "I'm Leaving", textStyle: .cancel) { [weak self] _ in
            self?.store.dispatch("onDeparture", ["segmentId": s.segmentId])
            self?.interfaceController?.popToRootTemplate(animated: true, completion: nil)
        }
        let info = CPInformationTemplate(title: s.title, layout: .leading, items: items, actions: [flip, route, leave])
        ic.pushTemplate(info, animated: true, completion: nil)
    }

    private func alert(_ message: String) {
        let ok = CPAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.interfaceController?.dismissTemplate(animated: true, completion: nil)
        }
        interfaceController?.presentTemplate(CPAlertTemplate(titleVariants: [message], actions: [ok]), animated: true, completion: nil)
    }

    private func label(for verdict: String) -> String {
        switch verdict {
        case "allowed": return "OK to park"
        case "forbidden": return "Do not park"
        case "unsure": return "Not sure"
        default: return "Restricted"
        }
    }

    private func pin(index: Int, verdict: String) -> UIImage {
        let color: UIColor = verdict == "allowed" ? .systemGreen : (verdict == "forbidden" ? .systemRed : .systemYellow)
        let size = CGSize(width: 36, height: 36)
        return UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 18),
                .foregroundColor: verdict == "allowed" || verdict == "forbidden" ? UIColor.white : UIColor.black,
            ]
            let s = NSString(string: "\(index)")
            let b = s.size(withAttributes: attrs)
            s.draw(at: CGPoint(x: (size.width - b.width) / 2, y: (size.height - b.height) / 2), withAttributes: attrs)
        }
    }
}
