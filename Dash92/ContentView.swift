import CoreBluetooth
import SwiftUI

struct ContentView: View {
    @StateObject private var ecu = ECUManager.shared
    @Environment(\.verticalSizeClass) private var vSizeClass
    @State private var showDTCs = false
    @State private var showFuel = false
    @State private var showDevices = false
    @State private var showTrips = false
    @State private var showHealth = false
    @State private var showCheckup = false
    @State private var showPerformance = false
    @State private var showDebugLog = false
    @State private var showVehicle = false
    @State private var infoTile: TileSpec?
    @State private var showFuelSetup = false
    @State private var page = 0

    var body: some View {
        NavigationStack {
            dashboardView
                .onAppear {
                    #if targetEnvironment(simulator)
                    // No Bluetooth in the simulator: sample history + demo data.
                    DemoData.seedIfEmpty(trips: ecu.trips, fuel: ecu.fuel)
                    ecu.startDemo()
                    #endif
                    #if DEBUG
                    openDebugScreen()
                    #endif
                }
                .onChange(of: ecu.state) { _, newState in
                    // Never let the screen sleep mid-drive.
                    UIApplication.shared.isIdleTimerDisabled = (newState == .connected)

                    // Lets dashboard warnings reach a locked phone mid-drive.
                    if newState == .connected, ecu.connectedName != "Demo" {
                        NoticeNotifier.requestAuthorization()
                    }
                    // First real connection: seed the odometer and fuel level.
                    if newState == .connected, ecu.connectedName != "Demo",
                       ecu.fuel.odometerKm == nil || ecu.fuel.current == nil,
                       !UserDefaults.standard.bool(forKey: FuelSetupView.deferredKey) {
                        showFuelSetup = true
                    }
                }
                .sheet(isPresented: $showFuelSetup) {
                    FuelSetupView(fuel: ecu.fuel)
                        .presentationDetents([.medium, .large])
                }
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(vSizeClass == .compact ? .hidden : .automatic, for: .navigationBar)
                .toolbar {
                    if vSizeClass != .compact {
                        ToolbarItem(placement: .topBarLeading) {
                            mainMenu
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            connectionControl
                        }
                    }
                }
                .navigationDestination(isPresented: $showTrips) {
                    TripsView(trips: ecu.trips, injectorFlowCcMin: ecu.fuel.injectorFlowCcMin)
                        .landscapeChrome()
                }
                .navigationDestination(isPresented: $showCheckup) {
                    CheckupView(ecu: ecu).landscapeChrome()
                }
                .navigationDestination(isPresented: $showHealth) {
                    EngineHealthView(logger: ecu.trips, ecu: ecu).landscapeChrome()
                }
                .navigationDestination(isPresented: $showPerformance) {
                    PerformanceView(ecu: ecu).landscapeChrome()
                }
                .navigationDestination(isPresented: $showDebugLog) {
                    DebugLogView().landscapeChrome()
                }
                .alert("Error", isPresented: .init(
                    get: { ecu.errorMessage != nil },
                    set: { if !$0 { ecu.errorMessage = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(ecu.errorMessage ?? "")
                }
                .sheet(isPresented: $showDTCs) {
                    DTCListView(ecu: ecu)
                        .presentationDetents([.medium, .large])
                }
                .sheet(isPresented: $showFuel) {
                    FuelView(fuel: ecu.fuel)
                }
                .sheet(isPresented: $showDevices) {
                    DeviceView(ecu: ecu)
                        .presentationDetents([.medium, .large])
                }
                .sheet(isPresented: $showVehicle) {
                    VehicleView(ecu: ecu, fuel: ecu.fuel)
                }
        }
    }

    #if DEBUG
    /// `-screen trips|health|checkup|fuel|fuelsetup|device|vehicle|dtc|log|performance|replay` opens that
    /// screen on launch and `-landscape YES` rotates, for simulator screenshots.
    private func openDebugScreen() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "landscape"),
           let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        guard let screen = defaults.string(forKey: "screen") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            switch screen {
            case "trips": showTrips = true
            case "health": showHealth = true
            case "checkup": showCheckup = true
            case "fuel": showFuel = true
            case "fuelsetup": showFuelSetup = true
            case "device": showDevices = true
            case "vehicle": showVehicle = true
            case "dtc": showDTCs = true
            case "log": showDebugLog = true
            case "performance": showPerformance = true
            case "replay":
                if let trip = ecu.trips.trips.last(where: { $0.end != nil }) {
                    ecu.startReplay(TripData.samples(at: ecu.trips.fileURL(for: trip)),
                                    title: Fmt.day(trip.start))
                    ecu.replay?.speed = 16
                }
            default: break
            }
        }
    }
    #endif

    /// Defers presentation until the Menu's dismiss transaction finishes —
    /// setting the flag inside the menu action can be swallowed by it.
    private func present(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: action)
    }

    private var pageDots: some View {
        HStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { i in
                Capsule()
                    .fill(page == i ? Color.primary.opacity(0.7) : Color.primary.opacity(0.2))
                    .frame(width: page == i ? 18 : 7, height: 7)
                    // Pad each dot so the tap target is finger-sized, not 7pt.
                    .padding(.horizontal, 5)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(duration: 0.35)) { page = i }
                    }
            }
        }
        .padding(.horizontal, 7)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private var mainMenu: some View {
        Menu {
            Button {
                present { showTrips = true }
            } label: {
                Label("Trips", systemImage: "map")
            }
            Button {
                present { showHealth = true }
            } label: {
                Label("Engine health", systemImage: "stethoscope")
            }
            Button {
                present { showFuel = true }
            } label: {
                Label("Fuel", systemImage: "fuelpump")
            }
            Button {
                present { showPerformance = true }
            } label: {
                Label("Performance", systemImage: "stopwatch")
            }
            Button {
                present { showDevices = true }
            } label: {
                Label("Device", systemImage: "antenna.radiowaves.left.and.right")
            }
            Button {
                present { showVehicle = true }
            } label: {
                Label("Vehicle", systemImage: "car.side")
            }
            Divider()
            Button {
                present { showDebugLog = true }
            } label: {
                Label("Debug Log", systemImage: "doc.text")
            }
            Button {
                ecu.startDemo()
            } label: {
                Label("Demo Mode", systemImage: "play.circle")
            }
        } label: {
            Image(systemName: "line.3.horizontal")
        }
    }

    @ViewBuilder
    private var connectionControl: some View {
        switch ecu.state {
        case .connected:
            Button {
                ecu.disconnect()
            } label: {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .foregroundStyle(.green)
            }
        case .connecting:
            Button {
                ecu.disconnect()
            } label: {
                ProgressView()
            }
        case .idle, .scanning:
            Button {
                if ecu.savedName != nil {
                    ecu.reconnect()
                } else {
                    showDevices = true
                }
            } label: {
                Image(systemName: "bolt.horizontal.circle")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Dashboard

    private var vehicle: VehicleProfile { VehicleStore.shared.profile }

    private var tiles: [TileSpec] {
        allTiles.filter { $0.label != "LTFT" || vehicle.supports(.ltft) }
    }

    private var allTiles: [TileSpec] {
        let d = ecu.data
        return [
            TileSpec(icon: "thermometer.medium", label: "ECT",
                     value: fmt(d.ectC, "%.0f"), unit: "°C",
                     fraction: d.ectC.map { $0 / 120 },
                     alert: (d.ectC ?? 0) > 105,
                     info: String(localized: "Engine coolant temperature. Normal once warm: 80–95 °C. Above 105 °C means overheating.")),
            TileSpec(icon: "wind", label: "IAT",
                     value: fmt(d.iatC, "%.0f"), unit: "°C",
                     fraction: d.iatC.map { $0 / 60 },
                     alert: (d.iatC ?? 30) > 65,
                     info: String(localized: "Intake air temperature. Colder air is denser and makes more power. It rises in stop-and-go traffic from engine bay heat. Above 65 °C is abnormal.")),
            TileSpec(icon: "gauge.with.dots.needle.bottom.50percent", label: "MAP",
                     value: fmt(d.mapMbar, "%.0f"), unit: "mbar",
                     fraction: d.mapMbar.map { $0 / 1050 },
                     alert: d.mapMbar.map { $0 < 100 || $0 > 1050 } ?? false,
                     info: String(localized: "Intake manifold absolute pressure — measures engine load. Idle: ~250–350 mbar. Wide open throttle: close to 1000 mbar (atmospheric pressure). Outside 100–1050 mbar points to a faulty sensor.")),
            TileSpec(icon: "pedal.accelerator", label: "TPS",
                     value: fmt(d.tpsPct, "%.0f"), unit: "%",
                     fraction: d.tpsPct.map { $0 / 100 },
                     info: String(localized: "Throttle plate position. 0% = foot off the pedal, 100% = wide open throttle.")),
            TileSpec(icon: "minus.plus.batteryblock", label: "BAT",
                     value: fmt(d.batteryV, "%.1f"), unit: "V",
                     fraction: d.batteryV.map { ($0 - 8) / 8 },
                     alert: d.batteryV.map { $0 < 11.5 || $0 > 15.5 } ?? false,
                     info: String(localized: "Battery voltage as seen by the ECU. Engine running (alternator charging): 13.5–14.5 V. Below 11.5 V = not charging enough; above 15.5 V = alternator overcharging.")),
            TileSpec(icon: "waveform.path.ecg", label: d.closedLoop ? "O2 · CL" : "O2 · OL",
                     value: fmt(d.o2V, "%.2f"), unit: "V",
                     fraction: d.o2V.map { $0 / 1.0 },
                     info: String(localized: "Oxygen sensor voltage (in the exhaust). In closed loop (CL) it swings between ~0.1 V and ~0.9 V — swinging is a sign of health. CL = ECU trimming the mixture from the sensor; OL (open loop) = fixed tables (cold engine or wide open throttle).")),
            TileSpec(icon: "fuelpump", label: "INJ",
                     value: fmt(d.injMs, "%.1f"), unit: "ms",
                     fraction: d.injMs.map { $0 / 15 },
                     alert: (d.injMs ?? 0) > 12,
                     info: String(localized: "Injector open time per cycle (pulse width). Grows with load and rpm. Above 12 ms the injectors are near their limit.")),
            TileSpec(icon: "bolt", label: "IGN",
                     value: fmt(d.ignAdvDeg, "%.1f"), unit: "°",
                     fraction: d.ignAdvDeg.map { ($0 + 6) / 46 },
                     alert: (d.ignAdvDeg ?? 15) < 0,
                     info: String(localized: "Ignition advance — how many degrees before top dead center the spark fires. The ECU varies it with rpm and load. Negative advance (retard) suggests knock or a problem.")),
            TileSpec(icon: "plusminus", label: "STFT",
                     value: fmt(d.stftPct, "%+.1f"), unit: "%",
                     fraction: d.stftPct.map { ($0 + 20) / 40 },
                     alert: d.stftPct.map { abs($0) > 10 } ?? false,
                     info: String(localized: "Short-term fuel trim — how much the ECU is correcting fuel right now, guided by the O2 sensor. Close to 0% is ideal; beyond ±10% means the mixture is off (vacuum leak, dirty injector, weak sensor).")),
            TileSpec(icon: "plusminus.circle", label: "LTFT",
                     value: fmt(d.ltftPct, "%+.1f"), unit: "%",
                     fraction: d.ltftPct.map { ($0 + 20) / 40 },
                     alert: d.ltftPct.map { abs($0) > 10 } ?? false,
                     info: String(localized: "Long-term fuel trim — the correction the ECU has learned over time. Close to 0% is healthy; a persistently high value points to a mechanical problem (chronically rich or lean).")),
            TileSpec(icon: "waveform", label: "KNK",
                     value: fmt(d.knockV, "%.2f"), unit: "V",
                     fraction: d.knockV.map { $0 / 5 },
                     info: String(localized: "Knock sensor voltage. Block vibration becomes an electrical signal — values climbing hard under load mean knock (lean mixture, too much advance or bad fuel).")),
            TileSpec(icon: "engine.combustion.badge.exclamationmark", label: "MIS",
                     value: d.misfireCylinders.isEmpty ? "OK"
                        : d.misfireCylinders.map(String.init).joined(separator: ","),
                     unit: d.misfireCylinders.isEmpty ? "" : "cil",
                     fraction: nil,
                     alert: !d.misfireCylinders.isEmpty,
                     info: String(localized: "Misfire per cylinder. \"OK\" = none; numbers show which cylinders are misfiring — plug, wire, injector or compression.")),
        ]
    }

    private var fuelTile: TileSpec {
        let fuel = ecu.fuel
        return TileSpec(icon: "fuelpump.fill", label: "FUEL",
                        value: fuel.remainingL.map { String(format: "%.1f", locale: .current, $0) } ?? "--",
                        unit: "L",
                        fraction: fuel.remainingL.map { $0 / max(fuel.current?.tankSizeL ?? 45, 1) },
                        alert: (fuel.remainingL ?? 99) < 5,
                        opensFuel: true)
    }

    private var showWarmup: Bool {
        !Self.screenshotMode && ecu.state == .connected && !ecu.warmedUp
            && ecu.data.ectC != nil && ecu.data.rpm > 0
    }

    /// DEBUG `-screenshots YES`: no warmup screen, no banners (README shots).
    #if DEBUG
    private static let screenshotMode = UserDefaults.standard.bool(forKey: "screenshots")
    #else
    private static let screenshotMode = false
    #endif

    @ViewBuilder
    private var dashboardView: some View {
        ZStack(alignment: .top) {
            if showWarmup {
                WarmupView(ecu: ecu)
            } else {
                TabView(selection: $page) {
                    clusterPage.tag(0)
                    cardsPage.tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }

            // Banners live in the ZStack (not .overlay on the TabView) so their
            // taps/drags aren't swallowed by the page controller underneath.
            GlassEffectContainer(spacing: 6) {
                VStack(spacing: 6) {
                    ForEach(Self.screenshotMode ? [] : ecu.notices) { notice in
                        NoticeBanner(notice: notice) { ecu.dismissNotice(notice) }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            // Sit below the fixed corner controls, not underneath them.
            .padding(.horizontal, vSizeClass == .compact ? 62 : 16)
            .padding(.top, vSizeClass == .compact ? 12 : 4)
            .animation(.spring(duration: 0.3), value: ecu.notices)
            .zIndex(1)

            // Tappable page dots — reliable navigation regardless of whether the
            // cards ScrollView eats the horizontal swipe.
            if !showWarmup {
                pageDots
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 6)
            }

            if ecu.replay != nil {
                ReplayBar(ecu: ecu)
                    .frame(maxWidth: 520)
                    .padding(.horizontal, vSizeClass == .compact ? 62 : 16)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 40)
                    .zIndex(1)
            }

            // Fixed corner controls in landscape: they never move; only the
            // TabView content slides underneath them.
            if vSizeClass == .compact && !showWarmup {
                mainMenu
                    .font(.title2)
                    .foregroundStyle(.primary)
                    .frame(width: 24, height: 24)
                    .padding(12)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, 8)
                    .padding(.top, 10)
                connectionControl
                    .font(.title2)
                    .frame(width: 24, height: 24)
                    .padding(12)
                    .glassEffect(ecu.state == .connected
                                 ? .regular.tint(.green.opacity(0.2)).interactive()
                                 : .regular.interactive(),
                                 in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 8)
                    .padding(.top, 10)
            }
        }
        .background {
            ZStack {
                DashboardBackground()
                // VTEC engaged: the whole dashboard fades to flat red.
                Color.vtecRed
                    .opacity(ecu.data.vtec && !showWarmup ? 1 : 0)
                    .ignoresSafeArea()
            }
            .animation(Self.vtecFade(ecu.data.vtec), value: ecu.data.vtec)
        }
        // A replay started from a trip takes over the dashboard.
        .onChange(of: ecu.replay != nil) { _, replaying in
            if replaying { showTrips = false }
        }
        .alert(infoTile?.label ?? "", isPresented: .init(
            get: { infoTile != nil },
            set: { if !$0 { infoTile = nil } }
        ), presenting: infoTile) { _ in
            Button("OK", role: .cancel) {}
        } message: { spec in
            Text(spec.info)
        }
    }

    private func tileGrid<Tiles: RandomAccessCollection>(_ specs: Tiles, columns: Int,
                                                         spacing: CGFloat) -> some View
    where Tiles.Element == TileSpec {
        // One container renders every tile's glass in a single pass — much
        // cheaper than 13 independent glass layers redrawing at ~7 Hz.
        GlassEffectContainer {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns),
                      spacing: spacing) {
                ForEach(Array(specs)) { spec in
                    Button {
                        if spec.opensFuel {
                            showFuel = true
                        } else {
                            infoTile = spec
                        }
                    } label: {
                        GaugeTile(spec: spec)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var sideGauges: [SideGauge] {
        let d = ecu.data
        let fuel = ecu.fuel
        let tank = fuel.current?.tankSizeL ?? 45
        return [
            SideGauge(icon: "thermometer.medium", value: fmt(d.ectC, "%.0f"),
                      minLabel: "0", maxLabel: "120 °C",
                      fraction: (d.ectC ?? 0) / 120, alert: (d.ectC ?? 0) > 105),
            SideGauge(icon: "pedal.accelerator", value: fmt(d.tpsPct, "%.0f"),
                      minLabel: "0", maxLabel: "100 %",
                      fraction: (d.tpsPct ?? 0) / 100),
            SideGauge(icon: "fuelpump.fill", value: fuel.remainingL.map { String(format: "%.1f", locale: .current, $0) } ?? "--",
                      minLabel: "0", maxLabel: String(format: "%.0f L", locale: .current, tank),
                      fraction: (fuel.remainingL ?? 0) / max(tank, 1),
                      alert: (fuel.remainingL ?? 99) < 5),
            SideGauge(icon: "gauge.with.dots.needle.bottom.50percent", value: fmt(d.mapMbar, "%.0f"),
                      minLabel: "0", maxLabel: "1050",
                      fraction: (d.mapMbar ?? 0) / 1050),
        ]
    }

    private var checkEngineOn: Bool {
        ecu.data.mil || !ecu.dtcs.isEmpty
    }

    @ViewBuilder
    private var odometerText: some View {
        if let odo = ecu.fuel.odometerKm {
            HStack(spacing: 6) {
                RollingOdometer(km: odo)
                Text("km")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
        }
    }

    // MARK: Cluster page — RPM dial | key info | speed dial

    /// Red accents turn white while the VTEC background is red.
    private var hot: Color { ecu.data.vtec ? .white : .red }
    private var vtecMix: Double { ecu.data.vtec ? 1 : 0 }

    /// Quick fade in when VTEC engages, slower fade out when it drops.
    static func vtecFade(_ on: Bool) -> Animation {
        on ? .easeIn(duration: 0.25) : .easeOut(duration: 0.6)
    }

    private var rpmDial: some View {
        ZStack {
            DialGauge(value: ecu.data.rpm, maxValue: vehicle.tachMaxRpm, redlineFrom: vehicle.redlineRpm,
                      minorStep: 250, majorStep: 1000, labelStep: 1000, labelDivisor: 1000,
                      sides: [sideGauges[0], sideGauges[1]], vtecMix: vtecMix)
                .animation(Self.vtecFade(ecu.data.vtec), value: ecu.data.vtec)
            VStack(spacing: 0) {
                Text("\(Int(ecu.data.rpm))")
                    .font(.system(size: 34, weight: .heavy))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(ecu.data.rpm >= vehicle.redlineRpm ? hot : Color.primary)
                    .animation(Self.vtecFade(ecu.data.vtec), value: ecu.data.vtec)
                Text("rpm")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if vehicle.hasVTEC {
                    Text("VTEC")
                        .font(.system(size: 10, weight: .black).width(.expanded).italic())
                        .foregroundStyle(ecu.data.vtec ? AnyShapeStyle(hot) : AnyShapeStyle(.quaternary))
                        .animation(Self.vtecFade(ecu.data.vtec), value: ecu.data.vtec)
                        .padding(.top, 8)
                }
            }
        }
    }

    private var speedDial: some View {
        ZStack {
            DialGauge(value: ecu.data.speedKmh, maxValue: 180,
                      minorStep: 5, majorStep: 20, labelStep: 20, labelDivisor: 1,
                      sides: [sideGauges[2], sideGauges[3]], vtecMix: vtecMix)
                .animation(Self.vtecFade(ecu.data.vtec), value: ecu.data.vtec)
            VStack(spacing: 0) {
                Text("\(Int(ecu.data.speedKmh))")
                    .font(.system(size: 40, weight: .heavy))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("km/h")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var clusterCenter: some View {
        Button {
            showDTCs = true
        } label: {
            Image(systemName: "engine.combustion.fill")
                .font(.title3)
                .foregroundStyle(checkEngineOn ? AnyShapeStyle(.yellow) : AnyShapeStyle(.quaternary))
                .shadow(color: checkEngineOn ? .yellow.opacity(0.6) : .clear, radius: 6)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var clusterPage: some View {
        if vSizeClass == .compact {
            // Everything (dials + corner controls) shares one full-bleed layer
            // so the buttons stay pinned to the real screen corners.
            HStack(spacing: 0) {
                rpmDial
                clusterCenter
                    .frame(width: 40)
                speedDial
            }
            .padding(.top, 44)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: .leading)
        } else {
            VStack(spacing: 6) {
                rpmDial
                clusterCenter
                    .padding(.vertical, 4)
                speedDial
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: Cards page — full sensor grid

    private var cardsPage: some View {
        ScrollView {
            tileGrid(tiles + [fuelTile], columns: vSizeClass == .compact ? 4 : 2, spacing: 10)
                .padding(.horizontal, 10)
                // Clear the fixed corner controls in landscape; in portrait,
                // add breathing room below the menu/connection buttons.
                .padding(.top, vSizeClass == .compact ? 76 : 20)
        }
        .ignoresSafeArea(edges: vSizeClass == .compact ? .leading : [])
    }

    private func fmt(_ value: Double?, _ format: String) -> String {
        value.map { String(format: format, locale: .current, $0) } ?? "--"
    }
}

struct TileSpec: Identifiable {
    var id: String { label }
    let icon: String
    let label: String
    let value: String
    let unit: String
    var fraction: Double?
    var alert = false
    var info = ""
    var opensFuel = false
}

struct GaugeTile: View {
    let spec: TileSpec

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(spec.label)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Image(systemName: spec.icon)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(spec.value)
                    .font(.system(size: 17, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(spec.alert ? .red : .primary)
                Text(spec.unit)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.systemGray5))
                    Capsule()
                        .fill(spec.alert ? Color.red : Color.primary.opacity(0.75))
                        .frame(width: geo.size.width * min(max(spec.fraction ?? 0, 0), 1))
                }
            }
            .frame(height: 2.5)
        }
        .padding(9)
        .glassEffect((spec.alert ? Glass.regular.tint(.red.opacity(0.35)) : .regular).interactive(),
                     in: .rect(cornerRadius: 14))
        .overlay {
            if spec.alert {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.red.opacity(0.5), lineWidth: 1)
            }
        }
    }
}

/// Curved side meter: min at the bottom tip, max at the top tip, current
/// value inside the arc with an SF Symbol as its label (hondash-style).
struct SideGauge {
    let icon: String
    let value: String
    let minLabel: String
    let maxLabel: String
    let fraction: Double
    var alert = false
}

/// Automotive-style tachometer: 270° sweep, 0–9000 RPM, redline from 7000,
/// floating needle so the digital speed stays readable in the middle.
/// `sides` = [left outer, left inner, right outer, right inner] curved bars.
/// Automotive dial: 270° sweep, minor/major ticks, optional redline band and
/// floating needle. `sides` (0 or 2) draws full-height curved meters hugging
/// each side of the dial — left climbs 138°→222°, right climbs 42°→−42°.
struct DialGauge: View, Animatable {
    let value: Double
    let maxValue: Double
    var redlineFrom: Double?
    let minorStep: Double
    let majorStep: Double
    let labelStep: Double
    var labelDivisor: Double = 1
    var sides: [SideGauge] = []
    /// 0 = red needle/redline, 1 = white (over the red VTEC background).
    /// Animatable, so the Canvas colours fade along with the background.
    var vtecMix: Double = 0

    var animatableData: Double {
        get { vtecMix }
        set { vtecMix = newValue }
    }

    private var hot: Color { Color.red.mix(with: .white, by: vtecMix) }

    private let startAngle = 135.0  // degrees; sweep 270° clockwise
    private let sweep = 270.0

    private func angle(for v: Double) -> Double {
        Angle.degrees(startAngle + sweep * v / maxValue).radians
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = sides.isEmpty
                ? min(size.width, size.height) / 2 - 6
                : min(size.height / 2 - 16, size.width / 2 - 56) - 4

            func point(_ angle: Double, _ r: CGFloat) -> CGPoint {
                CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            }

            // Side meters on the dial's circumference, one per side.
            if sides.count == 2 {
                let arcR = radius + 40
                let segments: [(gauge: SideGauge, from: Double, to: Double, climbUp: Bool)] = [
                    (sides[0], 138, 222, true),
                    (sides[1], -42, 42, false),
                ]
                for seg in segments {
                    var track = Path()
                    track.addArc(center: center, radius: arcR,
                                 startAngle: .degrees(seg.from), endAngle: .degrees(seg.to),
                                 clockwise: false)
                    context.stroke(track, with: .color(Color(.systemGray5)),
                                   style: StrokeStyle(lineWidth: 9, lineCap: .round))

                    let f = min(max(seg.gauge.fraction, 0), 1)
                    if f > 0.02 {
                        let span = seg.to - seg.from
                        var fill = Path()
                        if seg.climbUp {
                            fill.addArc(center: center, radius: arcR,
                                        startAngle: .degrees(seg.from),
                                        endAngle: .degrees(seg.from + span * f),
                                        clockwise: false)
                        } else {
                            fill.addArc(center: center, radius: arcR,
                                        startAngle: .degrees(seg.to - span * f),
                                        endAngle: .degrees(seg.to),
                                        clockwise: false)
                        }
                        context.stroke(fill, with: .color(seg.gauge.alert ? .red : .primary.opacity(0.7)),
                                       style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    }

                    // Min at the bottom tip, max at the top tip.
                    let bottomAngle = seg.climbUp ? seg.from : seg.to
                    let topAngle = seg.climbUp ? seg.to : seg.from
                    let bottomTip = point(Angle.degrees(bottomAngle).radians, arcR)
                    let topTip = point(Angle.degrees(topAngle).radians, arcR)
                    context.draw(
                        Text(seg.gauge.minLabel)
                            .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Color.secondary),
                        at: CGPoint(x: bottomTip.x, y: bottomTip.y + 14))
                    context.draw(
                        Text(seg.gauge.maxLabel)
                            .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Color.secondary),
                        at: CGPoint(x: topTip.x, y: topTip.y - 14))

                    // Current value inside the arc (between arc and dial), icon under it.
                    let mid = Angle.degrees((seg.from + seg.to) / 2).radians
                    let inner = point(mid, arcR - 22)
                    context.draw(
                        Text(seg.gauge.value)
                            .font(.system(size: 13, weight: .bold)).monospacedDigit()
                            .foregroundStyle(seg.gauge.alert ? Color.red : Color.primary),
                        at: CGPoint(x: inner.x, y: inner.y - 6))
                    context.draw(
                        Text("\(Image(systemName: seg.gauge.icon))")
                            .font(.system(size: 10))
                            .foregroundStyle(seg.gauge.alert ? Color.red : Color.secondary),
                        at: CGPoint(x: inner.x, y: inner.y + 8))
                }
            }

            // Redline band along the rim
            if let redline = redlineFrom {
                var band = Path()
                band.addArc(center: center, radius: radius - 3,
                            startAngle: .degrees(startAngle + sweep * redline / maxValue),
                            endAngle: .degrees(startAngle + sweep),
                            clockwise: false)
                context.stroke(band, with: .color(hot.opacity(0.85)),
                               style: StrokeStyle(lineWidth: 6, lineCap: .butt))
            }

            // Ticks
            for tick in stride(from: 0.0, through: maxValue, by: minorStep) {
                let a = angle(for: tick)
                let isMajor = tick.truncatingRemainder(dividingBy: majorStep) == 0
                let inner = radius - (isMajor ? 18 : 11)
                var line = Path()
                line.move(to: point(a, inner))
                line.addLine(to: point(a, radius - 2))
                let isRed = redlineFrom.map { tick >= $0 } ?? false
                let color: Color = isRed ? hot : (isMajor ? .primary : Color(.systemGray3))
                context.stroke(line, with: .color(color),
                               style: StrokeStyle(lineWidth: isMajor ? 2.5 : 1, lineCap: .round))
            }

            // Numerals
            for tick in stride(from: 0.0, through: maxValue, by: labelStep) {
                let a = angle(for: tick)
                let isRed = redlineFrom.map { tick >= $0 } ?? false
                context.draw(
                    Text("\(Int(tick / labelDivisor))")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isRed ? hot : Color.primary.opacity(0.75)),
                    at: point(a, radius - 32)
                )
            }

            // Needle (floating — leaves the center clear)
            let clamped = min(max(value, 0), maxValue)
            let na = angle(for: clamped)
            var needle = Path()
            needle.move(to: point(na, radius * 0.52))
            needle.addLine(to: point(na, radius - 8))
            context.addFilter(.shadow(color: hot.opacity(0.9), radius: 5))
            context.stroke(needle, with: .color(hot),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
        .aspectRatio(sides.isEmpty ? 1 : 1.26, contentMode: .fit)
        .animation(.linear(duration: 0.1), value: value)
    }
}
/// Dismissable alert banner shown at the top of the dashboard.
/// Dismiss via the X or by swiping it upward.
struct NoticeBanner: View {
    let notice: ECUManager.Notice
    let onDismiss: () -> Void
    @State private var dragY: CGFloat = 0

    var body: some View {
        banner
            .offset(y: min(dragY, 0))
            .opacity(dragY < 0 ? max(0.3, 1 + Double(dragY) / 120) : 1)
            // simultaneousGesture (not gesture) so the X button's tap still
            // fires — a plain .gesture drag on the container swallows it.
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { dragY = $0.translation.height }
                    .onEnded { value in
                        if value.translation.height < -30 {
                            onDismiss()
                        } else {
                            withAnimation(.spring(duration: 0.25)) { dragY = 0 }
                        }
                    }
            )
    }

    private var banner: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(notice.critical ? Color.red : Color.orange)
            Text(notice.text)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .contentShape(Rectangle())   // enlarge tap target beyond the glyph
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(notice.critical ? .regular.tint(.red.opacity(0.25)) : .regular.tint(.orange.opacity(0.18)),
                     in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Mechanical-style rolling odometer: black digit wheels that roll upward.
/// The units wheel creeps continuously with the fraction of the km; each
/// higher wheel only rolls while everything below it wraps 9 → 0.
struct RollingOdometer: View {
    let km: Double
    var wheels = 6

    private let digitHeight: CGFloat = 18
    private let digitWidth: CGFloat = 13

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach((0..<wheels).reversed(), id: \.self) { power in
                wheel(position: wheelPosition(power: power))
            }
        }
        .animation(.linear(duration: 1), value: km)
    }

    /// Continuous wheel position (0..<10) for the 10^power digit.
    private func wheelPosition(power: Int) -> Double {
        let unit = pow(10.0, Double(power))
        let digit = (km / unit).truncatingRemainder(dividingBy: 10)
        if power == 0 { return digit }   // units wheel creeps with the km fraction

        // Higher wheels roll only during the last 1 km of their decade.
        let below = km.truncatingRemainder(dividingBy: unit)
        let rollWindow = unit - 1
        let fraction = below > rollWindow ? below - rollWindow : 0
        return floor(digit) + fraction
    }

    private func wheel(position: Double) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<11, id: \.self) { d in
                Text("\(d % 10)")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: digitWidth, height: digitHeight)
            }
        }
        .offset(y: -CGFloat(position) * digitHeight)
        .frame(width: digitWidth, height: digitHeight, alignment: .top)
        .clipped()
        .background(
            Color(white: 0.12),
            in: RoundedRectangle(cornerRadius: 2.5)
        )
    }
}

/// Cold-engine screen: giant coolant temp until it reaches 80 °C.
struct WarmupView: View {
    @ObservedObject var ecu: ECUManager

    @Environment(\.verticalSizeClass) private var vSizeClass

    var body: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(systemName: "thermometer.medium")
                .font(.system(size: 34))
                .foregroundStyle(.blue)
            Text("\(Int(ecu.data.ectC ?? 0))")
                .font(.system(size: vSizeClass == .compact ? 68 : 96, weight: .heavy))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text("°C — warming up")
                .font(.headline)
                .foregroundStyle(.secondary)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.systemGray5))
                    Capsule()
                        .fill(.blue)
                        .frame(width: geo.size.width
                               * min(max(((ecu.data.ectC ?? 20) - 20) / 60, 0), 1))
                }
            }
            .frame(height: 6)
            .padding(.horizontal, 60)
            .frame(maxWidth: 360)

            Text("\(Int(ecu.data.rpm)) rpm")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Button("Skip") { ecu.warmedUp = true }
                .buttonStyle(.glass)
                .controlSize(.large)
                .padding(.top, 8)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Flat black/white base shared by the dashboard and pushed screens.
struct DashboardBackground: View {
    var body: some View {
        Color(.systemBackground).ignoresSafeArea()
    }
}

extension View {
    /// Swaps a List's grouped background for the dashboard's flat one so
    /// pushed screens feel like part of the same surface.
    func dashboardBackground() -> some View {
        scrollContentBackground(.hidden).background { DashboardBackground() }
    }
}

/// Landscape only: the root dashboard hides the nav bar and floats round glass
/// controls in the corners. Pushed detail views otherwise fall back to the
/// native bar, so their back button lands in a different spot and jumps on
/// navigation. This hides the native bar and floats a matching back button at
/// the same corner, so controls stay aligned across the push. Portrait keeps
/// the native bar (already aligned there).
struct LandscapeChrome: ViewModifier {
    @Environment(\.verticalSizeClass) private var vSizeClass
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        if vSizeClass == .compact {
            content
                .toolbar(.hidden, for: .navigationBar)
                // Reserve the space the hidden nav bar used to, so list content
                // clears the floating back button instead of sliding under it.
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 44) }
                .overlay(alignment: .topLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.title2)
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                            .padding(12)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
                    .padding(.top, 10)
                }
        } else {
            content
        }
    }
}

extension View {
    /// See `LandscapeChrome`. Apply to pushed detail views so their back button
    /// lines up with the dashboard's floating menu button in landscape.
    func landscapeChrome() -> some View { modifier(LandscapeChrome()) }
}

#Preview {
    ContentView()
}
