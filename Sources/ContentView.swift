import SwiftUI
import MapKit

struct ContentView: View {
    @EnvironmentObject var game: GameModel
    @State private var command: MapCommand?

    var body: some View {
        ZStack(alignment: .top) {
            OSMMapView(chests: game.nearby, userLocation: game.location, command: $command)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                hud
                if let banner = game.banner {
                    Text(banner)
                        .font(.headline)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.yellow, in: Capsule())
                        .foregroundStyle(.black)
                        .transition(.scale.combined(with: .opacity))
                        .task(id: banner) {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            withAnimation { game.banner = nil }
                        }
                }
            }
            .padding(.horizontal)
            .animation(.spring, value: game.banner)

            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    Text("© OpenStreetMap contributors")
                        .font(.caption2)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                    Button { command = .centerUser } label: {
                        Image(systemName: "location.fill")
                            .font(.title3)
                            .padding(14)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .padding()
            }
        }
    }

    private var hud: some View {
        VStack(spacing: 6) {
            HStack {
                Label("\(game.coins)", systemImage: "bitcoinsign.circle.fill")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(.yellow)
                Spacer()
                VStack(alignment: .trailing) {
                    Text("👣 \(game.totalSteps) шагов")
                    Text("🧰 собрано: \(game.collectedCount)")
                }
                .font(.footnote)
            }
            HStack {
                Image(systemName: icon)
                Text(game.activity.rawValue)
                Spacer()
                Text(game.activity == .driving ? "−1 монета / 100 м" : "+1 монета / 10 шагов")
                    .foregroundStyle(game.activity == .driving ? .red : .green)
            }
            .font(.footnote.weight(.medium))

            Divider()

            if let n = game.nearest {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("📍 \(n.title) · \(n.coins) монет").fontWeight(.semibold)
                        Text("\(distance(game.nearestDistance)) \(game.nearestDirection)")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Показать") { command = .focus(n) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .font(.footnote)
            } else {
                Text(game.chestStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func distance(_ m: Double) -> String {
        m >= 1000 ? String(format: "%.1f км", m / 1000) : "\(Int(m)) м"
    }

    private var icon: String {
        switch game.activity {
        case .walking: return "figure.walk"
        case .driving: return "car.fill"
        case .still: return "figure.stand"
        case .unknown: return "questionmark.circle"
        }
    }
}
