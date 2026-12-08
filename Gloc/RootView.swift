import SwiftUI
import MapKit

struct RootView: View {
    @EnvironmentObject var engine: LocationEngine
    @EnvironmentObject var license: LicenseManager

    @StateObject private var me = MyLocation()
    @State private var camera: MapCameraPosition = .automatic
    @State private var centeredOnMe = false
    @State private var pin: Coord?
    @State private var pinName = ""
    @State private var showSearch = false
    @State private var showSetup = false
    @State private var showRoutes = false
    @State private var showSchedule = false
    @State private var showLicense = false
    @State private var joystickOn = false
    @State private var drawing = false
    @State private var draft: [Coord] = []
    @State private var routeName = ""

    var body: some View {
        ZStack {
            mapLayer.ignoresSafeArea()

            VStack(spacing: 12) {
                topBar
                Spacer()
                HStack {
                    Spacer()
                    sideButtons
                }
                if let err = engine.errorText {
                    Text(err)
                        .font(.footnote)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassBox(RoundedRectangle(cornerRadius: 18), tint: Color.red.opacity(0.35))
                        .onTapGesture { engine.errorText = nil }
                }
                if joystickOn && engine.phase == .live {
                    JoystickPanel().environmentObject(engine)
                }
                bottomCard
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showSearch) {
            SearchSheet { name, coord in
                pin = coord
                pinName = name
                camera = .region(MKCoordinateRegion(center: coord.cl,
                                                   latitudinalMeters: 1500, longitudinalMeters: 1500))
            }
            .buttonStyle(PressStyle())
        }
        .sheet(isPresented: $showSetup) {
            SetupSheet(service: engine.pairService, store: engine.pairingStore)
                .environmentObject(engine)
                .buttonStyle(PressStyle())
        }
        .sheet(isPresented: $showRoutes) {
            RoutesSheet(onDraw: {
                showRoutes = false
                drawing = true
                draft = []
                pin = nil
            })
            .environmentObject(engine)
            .buttonStyle(PressStyle())
        }
        .sheet(isPresented: $showSchedule) {
            ScheduleSheet(pin: pin, pinName: pinName)
                .environmentObject(engine)
                .buttonStyle(PressStyle())
        }
        .sheet(isPresented: $showLicense) {
            LicenseView()
                .environmentObject(license)
                .buttonStyle(PressStyle())
        }
        .onAppear {
            me.start()
            if !engine.hasPairingFile { showSetup = true }
        }
        .onChange(of: me.coordinate?.latitude) { _, _ in
            // First fix: zoom in close to where you are.
            guard !centeredOnMe, let c = me.coordinate else { return }
            centeredOnMe = true
            zoom(to: Coord(c))
        }
    }

    // MARK: Map (Apple Maps)
    private var mapLayer: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if engine.phase != .live { UserAnnotation() }
                if engine.phase == .live, let c = engine.coordinate {
                    Annotation("", coordinate: c.cl) {
                        Circle().fill(.blue).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(.white, lineWidth: 3))
                    }
                }
                if let p = pin {
                    Marker(pinName.isEmpty ? "Pin" : pinName, coordinate: p.cl)
                }
                if draft.count > 1 {
                    MapPolyline(coordinates: draft.map { $0.cl }).stroke(.cyan, lineWidth: 4)
                }
                ForEach(draft.indices, id: \.self) { i in
                    Annotation("", coordinate: draft[i].cl) {
                        Circle().fill(.cyan).frame(width: 10, height: 10)
                    }
                }
            }
            .mapStyle(.standard)
            .onTapGesture(count: 1, coordinateSpace: .local) { point in
                guard let c = proxy.convert(point, from: .local) else { return }
                if drawing {
                    draft.append(Coord(c))
                } else {
                    pin = Coord(c)
                    pinName = ""
                }
            }
        }
    }

    // MARK: Pieces
    private var topBar: some View {
        HStack(spacing: 10) {
            Button { showSearch = true } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("Where to?").foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .buttonStyle(GlassButtonStyle())

            Button { showLicense = true } label: {
                Image(systemName: license.isPro ? "checkmark.seal.fill" : "key.fill")
            }
            .buttonStyle(GlassCircleStyle())

            Button { showSetup = true } label: {
                Image(systemName: "gearshape.fill")
            }
            .buttonStyle(GlassCircleStyle())
        }
    }

    private var sideButtons: some View {
        VStack(spacing: 10) {
            Button { joystickOn.toggle() } label: { Image(systemName: "gamecontroller") }
                .buttonStyle(GlassCircleStyle())
                .opacity(engine.phase == .live ? 1 : 0.4)
                .disabled(engine.phase != .live)
            Button {
                zoom(to: engine.coordinate ?? me.coordinate.map { Coord($0) })
            } label: { Image(systemName: "location.fill") }
                .buttonStyle(GlassCircleStyle())
            Button { showRoutes = true } label: { Image(systemName: "point.topleft.down.to.point.bottomright.curvepath") }
                .buttonStyle(GlassCircleStyle())
            Button { showSchedule = true } label: { Image(systemName: "calendar") }
                .buttonStyle(GlassCircleStyle())
        }
    }

    @ViewBuilder private var bottomCard: some View {
        if drawing {
            card {
                Text("Drawing route").font(.title3.bold())
                Text("Tap the map to add points (\(draft.count) so far).")
                    .foregroundStyle(.secondary)
                TextField("Route name", text: $routeName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Undo") { if !draft.isEmpty { draft.removeLast() } }
                        .buttonStyle(GlassButtonStyle())
                    Button("Cancel", role: .cancel) { drawing = false; draft = [] }
                        .buttonStyle(GlassButtonStyle())
                    Button("Save") {
                        guard draft.count > 1 else { return }
                        engine.saveRoute(name: routeName.isEmpty ? "Route \(engine.routes.count + 1)" : routeName,
                                         points: draft)
                        drawing = false
                        draft = []
                        routeName = ""
                        showRoutes = true
                    }
                    .buttonStyle(SolidButtonStyle())
                    .opacity(draft.count < 2 ? 0.4 : 1)
                    .disabled(draft.count < 2)
                }
            }
        } else if let p = pin {
            card {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pinName.isEmpty ? "Dropped pin" : pinName).font(.title3.bold())
                        Text(p.label).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { pin = nil } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2)
                            .padding(8).contentShape(Circle())
                    }
                }
                Button {
                    Task { await engine.move(to: p); pin = nil; zoom(to: p) }
                } label: {
                    Text("Move here")
                }
                .buttonStyle(SolidButtonStyle())
            }
        } else {
            card {
                if engine.phase == .live {
                    HStack {
                        Label("Live", systemImage: "circle.fill")
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                        Text(Geo.format(engine.elapsed)).font(.title3.monospacedDigit())
                        Spacer()
                        if !license.isPro {
                            Text("Free left \(Geo.format(license.freeRemaining))")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if let c = engine.coordinate {
                        Text(c.label).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await engine.stop() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(SolidButtonStyle(tint: .red))
                } else {
                    Text(engine.phase == .connecting ? engine.status : "Tap the map or search to pick a spot.")
                        .font(.subheadline)
                    if engine.pendingTarget != nil {
                        Button("Cancel") { Task { await engine.stop() } }
                            .buttonStyle(GlassButtonStyle())
                    }
                    if !engine.hasPairingFile {
                        Text("Tap the gear to pair this iPhone first.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !license.isPro {
                        Text(license.freeRemaining > 0
                             ? "Free time left today: \(Geo.format(license.freeRemaining))"
                             : license.limitMessage)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func zoom(to c: Coord?) {
        guard let c else { return }
        withAnimation {
            camera = .region(MKCoordinateRegion(center: c.cl, latitudinalMeters: 1500, longitudinalMeters: 1500))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassBox(RoundedRectangle(cornerRadius: 28))
            // The card swallows taps so they never fall through and drop a pin on the map.
            .contentShape(RoundedRectangle(cornerRadius: 28))
            .onTapGesture {}
    }
}
