import Foundation
import CoreLocation
import CoreMotion

enum Activity: String {
    case unknown = "Определяю…"
    case still = "Стоишь"
    case walking = "Идёшь пешком"
    case driving = "Едешь на транспорте"
}

final class GameModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    // Настройки экономики
    static let stepsPerCoin = 10.0        // 10 шагов = 1 монета
    static let metersPerCoinLost = 100.0  // 100 м на транспорте = -1 монета
    static let collectRadius = 30.0       // метров

    @Published private(set) var coinsExact: Double
    @Published private(set) var totalSteps: Int
    @Published private(set) var location: CLLocation?
    @Published private(set) var activity: Activity = .unknown
    @Published private(set) var nearby: [Chest] = []
    @Published private(set) var nearest: Chest?
    @Published private(set) var nearestDistance: Double = 0
    @Published private(set) var nearestDirection: String = ""
    @Published private(set) var chestStatus: String = "Жду геопозицию…"
    @Published private(set) var collectedCount: Int
    @Published var banner: String?

    var coins: Int { Int(coinsExact) }

    private let lm = CLLocationManager()
    private let pedometer = CMPedometer()
    private let motion = CMMotionActivityManager()
    private let defaults = UserDefaults.standard

    private var collected: Set<String>
    private var known: [String: Chest]
    private var lastPedometerSteps = 0
    private var lastLocation: CLLocation?
    private var lastFetchCenter: CLLocation?
    private var lastAttempt = Date.distantPast
    private var fetching = false

    override init() {
        coinsExact = defaults.double(forKey: "coins")
        totalSteps = defaults.integer(forKey: "steps")
        collected = Set(defaults.stringArray(forKey: "collected") ?? [])
        collectedCount = collected.count
        known = OSMChests.loadCache()
        super.init()
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBest
        lm.distanceFilter = 5
        lm.activityType = .fitness
        lm.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        lm.requestWhenInUseAuthorization()
        startLocation()
        startPedometer()
        startActivity()
    }

    // MARK: Location

    private func startLocation() {
        lm.allowsBackgroundLocationUpdates = true
        lm.showsBackgroundLocationIndicator = true
        lm.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse:
            manager.requestAlwaysAuthorization()
            manager.startUpdatingLocation()
        case .authorizedAlways:
            manager.startUpdatingLocation()
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for loc in locations where loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy < 50 {
            handle(loc)
        }
    }

    private func handle(_ loc: CLLocation) {
        // Списание монет за поездку
        if activity == .driving, let prev = lastLocation {
            let d = loc.distance(from: prev)
            if d > 0 && d < 2000 {
                coinsExact = max(0, coinsExact - d / Self.metersPerCoinLost)
            }
        }
        lastLocation = loc
        location = loc

        requestChestsIfNeeded(loc)
        collectAndRefresh(loc)
        save()
    }

    // MARK: Сундуки (OpenStreetMap)

    private func requestChestsIfNeeded(_ loc: CLLocation) {
        if let c = lastFetchCenter, loc.distance(from: c) < 1000 { return }
        guard !fetching, Date().timeIntervalSince(lastAttempt) > 30 else { return }
        fetching = true
        lastAttempt = Date()
        chestStatus = "Ищу места на OpenStreetMap…"
        let coord = loc.coordinate
        Task {
            let result = await OSMChests.fetch(around: coord)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.fetching = false
                if let chests = result {
                    for c in chests { self.known[c.id] = c }
                    OSMChests.saveCache(self.known)
                    self.lastFetchCenter = loc
                    self.chestStatus = "Найдено мест: \(chests.count)"
                    if let l = self.location { self.collectAndRefresh(l) }
                } else {
                    self.chestStatus = "Не удалось загрузить сундуки (\(OSMChests.lastError)). Повторю через 30 с"
                    // повторяем, даже если игрок стоит на месте
                    DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak self] in
                        guard let self, let l = self.location else { return }
                        self.requestChestsIfNeeded(l)
                    }
                }
            }
        }
    }

    private func collectAndRefresh(_ loc: CLLocation) {
        var visible: [(chest: Chest, dist: Double)] = []
        for chest in known.values where !collected.contains(chest.id) {
            // быстрый отсев по градусам (~22 км)
            if abs(chest.lat - loc.coordinate.latitude) > 0.2 { continue }
            let d = loc.distance(from: CLLocation(latitude: chest.lat, longitude: chest.lon))
            if d <= Self.collectRadius {
                collected.insert(chest.id)
                coinsExact += Double(chest.coins)
                banner = "🧰 \(chest.title): +\(chest.coins) монет"
            } else if d < 20_000 {
                visible.append((chest, d))
            }
        }
        collectedCount = collected.count

        let ids = Set(visible.map { $0.chest.id })
        if ids != Set(nearby.map { $0.id }) {
            nearby = visible.map { $0.chest }
        }

        if let best = visible.min(by: { $0.dist < $1.dist }) {
            nearest = best.chest
            nearestDistance = best.dist
            nearestDirection = Self.directionName(
                Self.bearing(from: loc.coordinate, to: best.chest.coordinate))
        } else {
            nearest = nil
        }
    }

    private static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
        let dl = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    private static func directionName(_ bearing: Double) -> String {
        let names = ["на север", "на северо-восток", "на восток", "на юго-восток",
                     "на юг", "на юго-запад", "на запад", "на северо-запад"]
        return names[Int((bearing + 22.5) / 45) % 8]
    }

    // MARK: Pedometer

    private func startPedometer() {
        guard CMPedometer.isStepCountingAvailable() else { return }
        lastPedometerSteps = 0
        pedometer.startUpdates(from: Date()) { [weak self] data, _ in
            guard let self, let data else { return }
            DispatchQueue.main.async {
                let now = data.numberOfSteps.intValue
                let delta = now - self.lastPedometerSteps
                self.lastPedometerSteps = now
                guard delta > 0, self.activity != .driving else { return }
                self.totalSteps += delta
                self.coinsExact += Double(delta) / Self.stepsPerCoin
                self.save()
            }
        }
    }

    // MARK: Activity

    private func startActivity() {
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        motion.startActivityUpdates(to: .main) { [weak self] a in
            guard let self, let a else { return }
            if a.automotive && a.confidence != .low {
                self.activity = .driving
            } else if a.walking || a.running {
                self.activity = .walking
            } else if a.stationary {
                self.activity = .still
            }
        }
    }

    private func save() {
        defaults.set(coinsExact, forKey: "coins")
        defaults.set(totalSteps, forKey: "steps")
        defaults.set(Array(collected), forKey: "collected")
    }
}
