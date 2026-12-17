import SwiftUI
import MapKit

enum MapCommand {
    case centerUser
    case focus(Chest)
}

/// Тайлы OpenStreetMap вместо Apple Maps.
final class OSMTileOverlay: MKTileOverlay {
    init() {
        super.init(urlTemplate: "https://tile.openstreetmap.org/{z}/{x}/{y}.png")
        canReplaceMapContent = true
        maximumZ = 19
    }

    override func loadTile(at path: MKTileOverlayPath,
                           result: @escaping (Data?, Error?) -> Void) {
        var req = URLRequest(url: url(forTilePath: path))
        req.setValue(OSMChests.userAgent, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, error in
            result(data, error)
        }.resume()
    }
}

final class ChestAnnotation: NSObject, MKAnnotation {
    let chest: Chest
    var coordinate: CLLocationCoordinate2D { chest.coordinate }
    var title: String? { chest.title }
    var subtitle: String? { "\(chest.coins) монет" }
    init(_ chest: Chest) { self.chest = chest }
}

struct OSMMapView: UIViewRepresentable {
    let chests: [Chest]
    let userLocation: CLLocation?
    @Binding var command: MapCommand?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.addOverlay(OSMTileOverlay(), level: .aboveLabels)
        map.showsUserLocation = true
        map.showsCompass = true
        map.pointOfInterestFilter = .excludingAll
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let co = context.coordinator

        // Первое появление позиции — центрируем и включаем следование
        if let loc = userLocation, !co.didCenter {
            co.didCenter = true
            map.setRegion(MKCoordinateRegion(center: loc.coordinate,
                                             latitudinalMeters: 1200, longitudinalMeters: 1200),
                          animated: false)
            map.setUserTrackingMode(.follow, animated: false)
        }

        // Сундуки на карте
        let wanted = Dictionary(chests.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, ann) in co.annotations where wanted[id] == nil {
            map.removeAnnotation(ann)
            co.annotations[id] = nil
        }
        for (id, chest) in wanted where co.annotations[id] == nil {
            let ann = ChestAnnotation(chest)
            co.annotations[id] = ann
            map.addAnnotation(ann)
        }

        // Круг сбора (30 м) вокруг игрока
        if let loc = userLocation {
            let moved = co.circleCenter.map { loc.distance(from: $0) > 2 } ?? true
            if moved {
                if let old = co.circle { map.removeOverlay(old) }
                let circle = MKCircle(center: loc.coordinate, radius: GameModel.collectRadius)
                map.addOverlay(circle, level: .aboveLabels)
                co.circle = circle
                co.circleCenter = loc
            }
        }

        // Команды из интерфейса
        if let cmd = command {
            switch cmd {
            case .centerUser:
                map.setUserTrackingMode(.follow, animated: true)
            case .focus(let chest):
                map.setUserTrackingMode(.none, animated: false)
                var center = chest.coordinate
                var span = 800.0
                if let loc = userLocation {
                    center = CLLocationCoordinate2D(
                        latitude: (loc.coordinate.latitude + chest.lat) / 2,
                        longitude: (loc.coordinate.longitude + chest.lon) / 2)
                    let d = loc.distance(from: CLLocation(latitude: chest.lat, longitude: chest.lon))
                    span = max(800, d * 2.6)
                }
                map.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: span,
                                                 longitudinalMeters: span), animated: true)
                if let ann = co.annotations[chest.id] {
                    map.selectAnnotation(ann, animated: true)
                }
            }
            DispatchQueue.main.async { self.command = nil }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var annotations: [String: ChestAnnotation] = [:]
        var circle: MKCircle?
        var circleCenter: CLLocation?
        var didCenter = false

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tiles = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tiles)
            }
            if let circle = overlay as? MKCircle {
                let r = MKCircleRenderer(circle: circle)
                r.fillColor = UIColor.systemYellow.withAlphaComponent(0.25)
                r.strokeColor = .systemYellow
                r.lineWidth = 1.5
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let ann = annotation as? ChestAnnotation else { return nil }
            let id = "chest"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: ann, reuseIdentifier: id)
            view.annotation = ann
            view.glyphText = ann.chest.tier == 2 ? "👑" : "🧰"
            view.markerTintColor = [UIColor.systemOrange, .systemPurple, .systemRed][ann.chest.tier]
            view.canShowCallout = true
            view.displayPriority = ann.chest.tier == 2 ? .required
                : ann.chest.tier == 1 ? .defaultHigh : .defaultLow
            return view
        }
    }
}
