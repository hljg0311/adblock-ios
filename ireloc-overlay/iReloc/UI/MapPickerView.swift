import CoreLocation
import MapKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MapPickerView: View {
    private enum PostPlacesAction {
        case importGPX
        case importBackup
        case exportBackup
        case exportRouteGPX(SavedRoute)
        case exportFavoriteGPX(FavoriteLocation)
    }

    @ObservedObject var viewModel: iRelocViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var searchNamespace
    @State private var showFullScreenSearch = false
    @State private var searchTarget: SearchSelectionTarget = .inspectLocation
    @State private var selectedWaypointIndex: Int? = nil
    @State private var isRouteSpeedDrawerExpanded = false
    @State private var isJoystickSpeedDrawerExpanded = false
    @State private var isBottomDeckCollapsed = false
    @State private var bottomDeckDragOffset: CGFloat = 0
    @State private var cameraTarget: CLLocationCoordinate2D?
    @State private var pendingFlyToRealLocation = false
    @State private var cachedRealLocationWGS: CLLocationCoordinate2D?
    @State private var cachedRealLocationAt: Date?
    @State private var realLocationTimeoutWorkItem: DispatchWorkItem?
    @State private var visibleMapRegion: MKCoordinateRegion?
    private let realLocationCacheTTL: TimeInterval = 300.0
    private enum ActiveMapSheet: Identifiable {
        case places
        case share(SharedFileItem)
        case proxyRules
        case settings
        case manualCoords
        case protocolLogs

        var id: String {
            switch self {
            case .places: return "places"
            case .share(let item): return "share-\(item.id.uuidString)"
            case .proxyRules: return "proxyRules"
            case .settings: return "settings"
            case .manualCoords: return "manualCoords"
            case .protocolLogs: return "protocolLogs"
            }
        }
    }

    @State private var activeSheet: ActiveMapSheet?
    @State private var pendingPostPlacesAction: PostPlacesAction?
    @State private var showStopConfirm = false
    @State private var showSaveRouteAlert = false
    @State private var saveRouteName = ""
    @State private var copiedAddressToast = false
    @State private var copiedCoordsToast = false

    private var pendingCameraFocusKey: String? {
        guard let c = viewModel.pendingCameraFocus else { return nil }
        return "\(c.latitude),\(c.longitude)"
    }

    private var realLocationMapCoordinate: CLLocationCoordinate2D? {
        guard let wgs = cachedRealLocationWGS else { return nil }
        return viewModel.toMapCoordinate(wgs)
    }

    private var floatingCardMaxWidth: CGFloat {
        horizontalSizeClass == .regular ? 520 : .infinity
    }

    private var isRouteMode: Bool {
        viewModel.controlMode == .route || viewModel.isRouteSessionActive
    }

    private var isJoystickMode: Bool {
        viewModel.controlMode == .joystick || viewModel.isJoystickSessionActive
    }

    private var currentSearchRegion: MKCoordinateRegion {
        if let region = visibleMapRegion {
            if viewModel.mapSource.isPureWGS84,
               viewModel.gcj02CorrectionEnabled,
               !CoordinateTransform.isOutsideChina(lat: region.center.latitude, lon: region.center.longitude) {
                let gcjCenter = CoordinateTransform.wgs84ToGCJ02(lat: region.center.latitude, lon: region.center.longitude)
                return MKCoordinateRegion(center: gcjCenter, span: region.span)
            }
            return region
        }
        return MKCoordinateRegion(
            center: viewModel.activeMapCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )
    }

    init(viewModel: iRelocViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        ZStack(alignment: .top) {
            if viewModel.mapSource.isPureWGS84 {
                WebMercatorMapView(
                    activeCoordinate: viewModel.activeMapCoordinate,
                    activeHeadingDegrees: viewModel.activeHeadingDegrees,
                    isSessionRunning: viewModel.snapshot.isRunning,
                    pendingCoordinate: (isRouteMode || viewModel.isJoystickSessionActive) ? nil : viewModel.pendingMapCoordinate,
                    realLocationCoordinate: viewModel.snapshot.isRunning ? nil : realLocationMapCoordinate,
                    routePolyline: viewModel.routeMapPolylineCoordinates,
                    routeWaypoints: viewModel.routeMapWaypointCoordinates,
                    showActivePin: !isRouteMode || viewModel.isRouteSessionActive || viewModel.routeStartPreviewCoordinate != nil,
                    isFreehandDrawing: viewModel.isFreehandDrawing,
                    freehandHeadCoordinate: viewModel.freehandContinuationHeadMapCoordinate,
                    freehandTailCoordinate: viewModel.freehandContinuationTailMapCoordinate,
                    canDragRouteWaypoints: viewModel.canDragRouteWaypoints,
                    mapSource: viewModel.mapSource,
                    cameraTarget: $cameraTarget,
                    onTapCoordinate: { coord in
                        handleMapTap(coord)
                    },
                    onRegionChange: { region in
                        visibleMapRegion = region
                    },
                    onFinishFreehandStroke: { coords in
                        iRelocTheme.hapticMedium()
                        viewModel.commitFreehandStroke(mapCoordinates: coords)
                    },
                    onMoveRouteWaypoint: { index, coord in
                        iRelocTheme.hapticMedium()
                        viewModel.moveRouteWaypoint(at: index, toMapCoordinate: coord)
                    }
                )
                .ignoresSafeArea()
            } else {
                InteractiveMKMapView(
                    activeCoordinate: viewModel.activeMapCoordinate,
                    activeHeadingDegrees: viewModel.activeHeadingDegrees,
                    isSessionRunning: viewModel.snapshot.isRunning,
                    pendingCoordinate: (isRouteMode || viewModel.isJoystickSessionActive) ? nil : viewModel.pendingMapCoordinate,
                    realLocationCoordinate: viewModel.snapshot.isRunning ? nil : realLocationMapCoordinate,
                    routePolyline: viewModel.routeMapPolylineCoordinates,
                    routeWaypoints: viewModel.routeMapWaypointCoordinates,
                    showActivePin: !isRouteMode || viewModel.isRouteSessionActive || viewModel.routeStartPreviewCoordinate != nil,
                    isFreehandDrawing: viewModel.isFreehandDrawing,
                    freehandHeadCoordinate: viewModel.freehandContinuationHeadMapCoordinate,
                    freehandTailCoordinate: viewModel.freehandContinuationTailMapCoordinate,
                    canDragRouteWaypoints: viewModel.canDragRouteWaypoints,
                    mapStyle: viewModel.mapStyle,
                    cameraTarget: $cameraTarget,
                    onTapCoordinate: { coord in
                        handleMapTap(coord)
                    },
                    onRegionChange: { region in
                        visibleMapRegion = region
                    },
                    onFinishFreehandStroke: { coords in
                        iRelocTheme.hapticMedium()
                        viewModel.commitFreehandStroke(mapCoordinates: coords)
                    },
                    onMoveRouteWaypoint: { index, coord in
                        iRelocTheme.hapticMedium()
                        viewModel.moveRouteWaypoint(at: index, toMapCoordinate: coord)
                    }
                )
                .ignoresSafeArea()
            }

            VStack(spacing: 12) {
                Spacer(minLength: 0)

                if !viewModel.isFreehandDrawing && viewModel.isJoystickSessionActive {
                    HStack(alignment: .bottom, spacing: 12) {
                        JoystickPadView(
                            headingDegrees: viewModel.joystickProgress?.headingDegrees ?? 0,
                            isMoving: viewModel.joystickProgress?.isMoving ?? false,
                            isCruiseLocked: viewModel.joystickCruiseLocked,
                            isWaitingForLock: viewModel.joystickProgress?.isWaitingForStartLock ?? true,
                            onVectorChange: { mag, heading in
                                viewModel.updateJoystickInput(magnitude: mag, headingDegrees: heading)
                            }
                        )
                        Spacer()
                        joystickHeadingChip
                    }
                    .frame(maxWidth: floatingCardMaxWidth)
                    .padding(.horizontal, 4)
                }

                Group {
                    if viewModel.isFreehandDrawing && !viewModel.isRouteSessionActive {
                        compactFreehandDrawingCard
                    } else if isRouteMode {
                        routeControlCard
                            .modifier(BottomDeckInteractiveModifier(dragOffset: bottomDeckDragOffset, isCollapsed: isBottomDeckCollapsed))
                    } else if isJoystickMode {
                        joystickControlCard
                            .modifier(BottomDeckInteractiveModifier(dragOffset: bottomDeckDragOffset, isCollapsed: isBottomDeckCollapsed))
                    } else {
                        fixedLocationCard
                            .modifier(BottomDeckInteractiveModifier(dragOffset: bottomDeckDragOffset, isCollapsed: isBottomDeckCollapsed))
                    }
                }
                .frame(maxWidth: floatingCardMaxWidth)
            }
            .animation(statusBannerAnimation, value: activeStatusBannerAnimationKey)
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .ignoresSafeArea(.keyboard, edges: .bottom)

            VStack(spacing: 10) {
                if viewModel.isFreehandDrawing && !viewModel.isRouteSessionActive {
                    freehandDrawingBanner
                } else {
                    Color.clear
                        .frame(height: 44)
                        .overlay {
                            if !showFullScreenSearch {
                                searchBar
                                    .matchedGeometryEffect(id: "searchPill", in: searchNamespace)
                                    .transition(.opacity)
                            }
                        }

                    HStack(alignment: .top, spacing: 12) {
                        statusPillButton
                        Spacer(minLength: 4)
                        rightControlDock
                    }

                    if let interrupted = viewModel.interruptedSession, !viewModel.snapshot.isRunning {
                        interruptedRecoveryBanner(interrupted)
                            .transition(
                                .asymmetric(
                                    insertion: .move(edge: .top).combined(with: .opacity),
                                    removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                                )
                            )
                    }
                }
            }
            .frame(maxWidth: floatingCardMaxWidth)
            .padding(.horizontal, 16)
            .padding(.top, 10)

            if showFullScreenSearch {
                FullScreenSearchView(
                    viewModel: viewModel,
                    target: searchTarget,
                    searchRegion: currentSearchRegion,
                    namespace: searchNamespace,
                    onDismiss: {
                        closeFullScreenSearch()
                    },
                    onOpenManageFavorites: {
                        closeFullScreenSearch()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            activeSheet = .places
                        }
                    },
                    onFocusCamera: { coord in
                        cameraTarget = coord
                    }
                )
                .transition(.opacity)
                .zIndex(50)
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .sheet(item: $activeSheet, onDismiss: {
            DispatchQueue.main.async {
                executePendingPostPlacesAction()
            }
        }) { sheet in
            switch sheet {
            case .places:
                PlacesSheet(
                    viewModel: viewModel,
                    onSelect: { coord in
                        cameraTarget = coord
                    },
                    onImportGPX: {
                        pendingPostPlacesAction = .importGPX
                    },
                    onExportGPX: { route in
                        pendingPostPlacesAction = .exportRouteGPX(route)
                    },
                    onExportFavoriteGPX: { fav in
                        pendingPostPlacesAction = .exportFavoriteGPX(fav)
                    },
                    onExportBackup: {
                        pendingPostPlacesAction = .exportBackup
                    },
                    onImportBackup: {
                        pendingPostPlacesAction = .importBackup
                    }
                )
            case .share(let item):
                ActivityShareSheet(url: item.url)
            case .proxyRules:
                AntiSnapbackRulesSheet()
            case .settings:
                ConfigurationView(viewModel: viewModel)
            case .manualCoords:
                ManualCoordinateSheet(viewModel: viewModel) { coord in
                    cameraTarget = coord
                }
            case .protocolLogs:
                ProtocolLogsView(viewModel: viewModel)
            }
        }
        .onAppear {
            if let coord = viewModel.pendingCameraFocus {
                cameraTarget = coord
                viewModel.pendingCameraFocus = nil
            }
        }
        .irelocOnChange(of: pendingCameraFocusKey) { _ in
            if let coord = viewModel.pendingCameraFocus {
                cameraTarget = coord
                viewModel.pendingCameraFocus = nil
            }
        }
        .irelocOnChange(of: viewModel.coreLocation.latest) { latest in
            guard !viewModel.snapshot.isRunning,
                  let latest, latest.isProducedByAccessory != true else { return }
            let wgsCoord = CLLocationCoordinate2D(latitude: latest.latitude, longitude: latest.longitude)
            if pendingFlyToRealLocation {
                completeFlyToRealLocation(with: wgsCoord)
            } else if cachedRealLocationWGS != nil {
                cachedRealLocationWGS = wgsCoord
                cachedRealLocationAt = latest.timestamp
            }
        }
        .irelocOnChange(of: viewModel.coreLocation.isRequestingOneShot) { requesting in
            guard !requesting, pendingFlyToRealLocation, !viewModel.snapshot.isRunning else { return }
            finishRealLocationFallbackIfNeeded()
        }
        .confirmationDialog(L10n.tr("map.stop_confirm.title"), isPresented: $showStopConfirm, titleVisibility: .visible) {
            Button(L10n.tr("map.stop_confirm.button"), role: .destructive) {
                iRelocTheme.hapticMedium()
                viewModel.stopAndRestore()
            }
            Button(L10n.tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("map.stop_confirm.message"))
        }
        .alert(L10n.tr("route.save.title"), isPresented: $showSaveRouteAlert) {
            TextField(L10n.tr("route.save.placeholder"), text: $saveRouteName)
            Button(L10n.tr("common.cancel"), role: .cancel) {
                saveRouteName = ""
            }
            Button(L10n.tr("common.save")) {
                viewModel.saveCurrentRoute(name: saveRouteName)
                saveRouteName = ""
                iRelocTheme.hapticSuccess()
            }
        } message: {
            Text(L10n.tr("route.save.message"))
        }
    }

    // MARK: - Top Search Bar & Status Row

    private func executePendingPostPlacesAction() {
        guard let action = pendingPostPlacesAction else { return }
        pendingPostPlacesAction = nil
        switch action {
        case .importGPX:
            presentGPXImporter()
        case .importBackup:
            presentDataImporter()
        case .exportBackup:
            if let url = viewModel.exportBackupArchive() {
                activeSheet = .share(SharedFileItem(url: url))
            }
        case .exportRouteGPX(let route):
            if let url = viewModel.exportSavedRouteToGPX(route) {
                activeSheet = .share(SharedFileItem(url: url))
            }
        case .exportFavoriteGPX(let fav):
            if let url = viewModel.exportFavoriteToGPX(fav) {
                activeSheet = .share(SharedFileItem(url: url))
            }
        }
    }

    private func presentGPXImporter() {
        iRelocDocumentPicker.present(kind: .gpx) { url in
            if viewModel.importGPXFile(from: url) {
                iRelocTheme.hapticSuccess()
            }
        }
    }

    private func presentDataImporter() {
        iRelocDocumentPicker.present(kind: .backupOrGPX) { url in
            if viewModel.importDataFile(from: url) {
                iRelocTheme.hapticSuccess()
            }
        }
    }

    private func openFullScreenSearch(target: SearchSelectionTarget = .inspectLocation) {
        iRelocTheme.hapticLight()
        searchTarget = target
        withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
            showFullScreenSearch = true
        }
    }

    private func closeFullScreenSearch() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.90)) {
            showFullScreenSearch = false
        }
        selectedWaypointIndex = nil
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Button {
                openFullScreenSearch(target: .inspectLocation)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(iRelocTheme.primary)

                    Text(
                        isRouteMode
                            ? L10n.tr("route.search.placeholder")
                            : L10n.tr("map.search.placeholder")
                    )
                    .font(.subheadline)
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(iRelocTheme.outlineVariant.opacity(0.42))
                .frame(width: 0.6, height: 16)

            Button {
                iRelocTheme.hapticLight()
                activeSheet = .manualCoords
            } label: {
                Image(systemName: "location.viewfinder")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(iRelocTheme.primary)
                    .frame(width: 32, height: 32)
                    .background(iRelocTheme.skyBlue.opacity(0.12), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("manual.title"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 44)
        .background {
            Capsule()
                .fill(.regularMaterial)
                .overlay(Capsule().fill(iRelocTheme.pillGlassTint))
        }
        .overlay(
            Capsule()
                .strokeBorder(iRelocTheme.outlineVariant.opacity(0.60), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
    }

    private var statusPillButton: some View {
        let cornerRadius: CGFloat = viewModel.snapshot.isRunning ? 16 : 999
        return Button {
            iRelocTheme.hapticLight()
            activeSheet = .protocolLogs
        } label: {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        PulsingStatusDot(
                            color: statusDotColor,
                            isPulsing: viewModel.snapshot.isRunning
                        )
                        Text(statusPillTitle)
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(iRelocTheme.onSurface)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    if viewModel.snapshot.isRunning {
                        liveSimulationStatusLine
                    }
                }

                Image(systemName: "chevron.forward")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, viewModel.snapshot.isRunning ? 8 : 6)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(iRelocTheme.pillGlassTint)
                    )
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
            )
            .shadow(color: Color.black.opacity(0.07), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("tab.logs"))
    }

    private var liveSimulationStatusLine: some View {
        let live = viewModel.currentLiveCoordinateSummary
        return HStack(spacing: 5) {
            Image(
                systemName: viewModel.isRouteSessionActive
                    ? viewModel.routePreset.systemImage
                    : (viewModel.isJoystickSessionActive ? "gamecontroller.fill" : "location.fill")
            )
            .font(.caption2.weight(.semibold))
            .foregroundStyle(iRelocTheme.routeGreen)

            if viewModel.isRouteSessionActive, let prog = viewModel.trajectoryProgress {
                if viewModel.routePreset == .running,
                   let pace = RouteGeometry.formatPacePerKm(prog.currentSpeedMps) {
                    Text("\(pace) · \(Int((prog.progress * 100).rounded()))%")
                        .font(.caption2.monospaced().monospacedDigit().weight(.medium))
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else {
                    Text("\(RouteGeometry.formatSpeedKmh(prog.currentSpeedMps)) · \(Int((prog.progress * 100).rounded()))%")
                        .font(.caption2.monospaced().monospacedDigit().weight(.medium))
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            } else if viewModel.isJoystickSessionActive, let joy = viewModel.joystickProgress {
                Text("\(RouteGeometry.formatHeading(joy.headingDegrees)) · \(RouteGeometry.formatSpeedKmh(joy.currentSpeedMps))")
                    .font(.caption2.monospaced().monospacedDigit().weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } else {
                Text(String(format: "%.4f, %.4f · %.0fm", live.latitude, live.longitude, live.altitude))
                    .font(.caption2.monospaced().monospacedDigit().weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private var modeTogglePill: some View {
        HStack(spacing: 2) {
            ForEach(LocationControlMode.allCases) { mode in
                let selected = viewModel.controlMode == mode
                Button {
                    guard viewModel.controlMode != mode else { return }
                    iRelocTheme.hapticLight()
                    selectedWaypointIndex = nil
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.controlMode = mode
                    }
                } label: {
                    Text(mode.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(iRelocTheme.surfaceLowest)
                                    .overlay(
                                        Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.35), lineWidth: 0.6)
                                    )
                                    .shadow(color: iRelocTheme.cobaltBlue.opacity(0.10), radius: 6, y: 2)
                            }
                        }
                        .foregroundStyle(selected ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.snapshot.isRunning)
            }
        }
        .padding(4)
        .background {
            Capsule()
                .fill(iRelocTheme.surfaceLow.opacity(0.85))
                .overlay(
                    Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.38), lineWidth: 0.8)
                )
        }
    }

    private var rightControlDock: some View {
        VStack(spacing: 0) {
            Button {
                iRelocTheme.hapticLight()
                activeSheet = .settings
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(iRelocTheme.onSurface)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("settings.title"))

            Rectangle()
                .fill(iRelocTheme.outlineVariant.opacity(0.35))
                .frame(height: 0.7)

            Menu {
                Section(L10n.tr("map.menu.source")) {
                    ForEach(MapSource.allCases) { source in
                        Button {
                            viewModel.mapSource = source
                        } label: {
                            Label(source.shortTitle, systemImage: viewModel.mapSource == source ? "checkmark" : "globe")
                        }
                    }
                }
                if viewModel.mapSource == .appleNative {
                    Section(L10n.tr("map.menu.style")) {
                        ForEach(MapDisplayStyle.allCases) { style in
                            Button {
                                viewModel.mapStyle = style
                            } label: {
                                Label(style.title, systemImage: viewModel.mapStyle == style ? "checkmark" : "map")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(iRelocTheme.onSurface)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tint(iRelocTheme.onSurface)
            .accessibilityLabel(L10n.tr("map.menu.source"))

            Rectangle()
                .fill(iRelocTheme.outlineVariant.opacity(0.35))
                .frame(height: 0.7)

            Button {
                iRelocTheme.hapticLight()
                if viewModel.snapshot.isRunning {
                    cancelPendingRealLocation()
                    cameraTarget = viewModel.pendingMapCoordinate ?? viewModel.activeMapCoordinate
                } else {
                    beginLocateRealLocation()
                }
            } label: {
                ZStack {
                    if pendingFlyToRealLocation && !viewModel.snapshot.isRunning {
                        ProgressView()
                            .controlSize(.small)
                            .tint(iRelocTheme.primary)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    } else {
                        Image(systemName: viewModel.snapshot.isRunning ? "scope" : "location.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(iRelocTheme.primary)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.20), value: pendingFlyToRealLocation)
            }
            .buttonStyle(.plain)
            .disabled(pendingFlyToRealLocation && !viewModel.snapshot.isRunning)
            .accessibilityLabel(viewModel.snapshot.isRunning ? L10n.tr("map.pin.active") : L10n.tr("tab.location"))
        }
        .frame(width: 40)
        .background {
            Capsule()
                .fill(.regularMaterial)
                .overlay(Capsule().fill(iRelocTheme.pillGlassTint))
        }
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(iRelocTheme.outlineVariant.opacity(0.55), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
    }

    private var joystickHeadingChip: some View {
        let headingDeg = Int((viewModel.joystickProgress?.headingDegrees ?? 0).rounded()) % 360
        return VStack(alignment: .trailing, spacing: 2) {
            Text(L10n.tr("joystick.heading.live"))
                .font(.caption.weight(.medium))
                .foregroundStyle(iRelocTheme.onSurfaceVariant)
            Text(String(format: "%03d°", headingDeg))
                .font(.system(size: 26, weight: .light, design: .rounded).monospacedDigit())
                .foregroundStyle(iRelocTheme.onSurface)
                .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(iRelocTheme.pillGlassTint))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
    }

    private var freehandDrawingBanner: some View {
        let hasDrawn = viewModel.plannedRoutePoints.count >= 2 && viewModel.isFreehandAppending
        let accentTint = hasDrawn ? iRelocTheme.routeGreen : iRelocTheme.cobaltBlue
        return HStack(spacing: 10) {
            Image(systemName: hasDrawn ? "point.topleft.down.curvedto.point.bottomright.up" : "scribble.variable")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(hasDrawn ? iRelocTheme.routeGreen : iRelocTheme.cobaltBlue, in: Circle())
            Text(hasDrawn ? L10n.tr("route.freehand.continue_banner") : L10n.tr("route.freehand.banner"))
                .font(.caption.weight(.medium))
                .foregroundStyle(iRelocTheme.onSurface)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(hasDrawn ? L10n.tr("route.freehand.done") : L10n.tr("route.freehand.stop_draw")) {
                iRelocTheme.hapticLight()
                viewModel.cancelFreehandDrawing()
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                (hasDrawn ? iRelocTheme.routeGreen : iRelocTheme.amberSolid).opacity(0.16),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    (hasDrawn ? iRelocTheme.routeGreen : iRelocTheme.amberSolid).opacity(0.35),
                    lineWidth: 0.8
                )
            )
            .foregroundStyle(hasDrawn ? iRelocTheme.tertiary : iRelocTheme.amber)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(iRelocTheme.pillGlassTint))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(accentTint.opacity(0.40), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
    }

    private var compactFreehandDrawingCard: some View {
        let hasDrawn = viewModel.plannedRoutePoints.count >= 2
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    hasDrawn
                        ? L10n.format("route.freehand.drawn_distance", RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters))
                        : L10n.tr("route.freehand.drawing_title")
                )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(iRelocTheme.onSurface)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(
                    hasDrawn
                        ? L10n.tr("route.freehand.continue_subtitle")
                        : L10n.tr("route.freehand.drawing_subtitle")
                )
                    .font(.caption2)
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if viewModel.canUndoFreehandRoute {
                routeMiniIconButton("arrow.uturn.backward") {
                    viewModel.undoLastRouteWaypoint()
                }
            }
            if hasDrawn {
                routeMiniIconButton("arrow.counterclockwise") {
                    viewModel.resetFreehandStrokeForRedraw()
                }
            }
            Button(hasDrawn ? L10n.tr("route.freehand.done") : L10n.tr("route.freehand.stop_draw")) {
                iRelocTheme.hapticLight()
                viewModel.cancelFreehandDrawing()
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                hasDrawn ? iRelocTheme.routeGreen.opacity(0.16) : iRelocTheme.cardSurface,
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    hasDrawn ? iRelocTheme.routeGreen.opacity(0.35) : iRelocTheme.outlineVariant.opacity(0.55),
                    lineWidth: 0.85
                )
            )
            .foregroundStyle(hasDrawn ? iRelocTheme.tertiary : iRelocTheme.onSurface)
            .buttonStyle(.plain)
        }
        .irelocGlassCard(cornerRadius: 24, padding: 14)
    }

    private var statusDotColor: Color {
        switch viewModel.injectionPhase {
        case .activeConfirmed:
            return iRelocTheme.emerald
        case .injectingPendingLock, .waitingSubscription:
            return viewModel.needsLocationServiceRefresh ? iRelocTheme.amber : iRelocTheme.accent
        case .connecting:
            return iRelocTheme.amber
        case .idle:
            return iRelocTheme.accent
        }
    }

    private var statusPillTitle: String {
        switch viewModel.injectionPhase {
        case .activeConfirmed:
            return L10n.tr("map.status.confirmed")
        case .injectingPendingLock:
            return viewModel.needsLocationServiceRefresh
                ? L10n.format("map.status.pending_refresh", viewModel.snapshot.packetsAcknowledged)
                : L10n.format("map.status.switching", viewModel.snapshot.packetsAcknowledged)
        case .waitingSubscription:
            return viewModel.needsLocationServiceRefresh ? L10n.tr("map.status.auth_refresh") : L10n.tr("map.status.auth_waking")
        case .connecting:
            return L10n.tr("map.status.connecting")
        case .idle:
            return L10n.tr("map.status.idle")
        }
    }

    private func interruptedRecoveryBanner(_ record: InterruptedSessionRecord) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(iRelocTheme.amberSolid.opacity(0.14))
                Circle()
                    .strokeBorder(iRelocTheme.amberSolid.opacity(0.24), lineWidth: 0.8)
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(iRelocTheme.amber)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("map.interrupted.title"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(iRelocTheme.onSurface)
                    .lineLimit(1)
                Text(L10n.format("map.interrupted.subtitle", record.placeName))
                    .font(.caption)
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    iRelocTheme.hapticMedium()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                        viewModel.resumeInterruptedSession()
                    }
                    cameraTarget = viewModel.activeMapCoordinate
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(L10n.tr("common.restore"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(iRelocTheme.amber)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(iRelocTheme.amberSolid.opacity(0.16), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(iRelocTheme.amberSolid.opacity(0.36), lineWidth: 0.85)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()

                Button {
                    iRelocTheme.hapticLight()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        viewModel.dismissInterruptedSession()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .frame(width: 28, height: 28)
                        .background(iRelocTheme.cardSurface.opacity(0.85), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("common.close"))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(iRelocTheme.pillGlassTint))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [iRelocTheme.amberSolid.opacity(0.08), Color.clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(iRelocTheme.amberSolid.opacity(0.28), lineWidth: 0.85)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
    }

    // MARK: - Shared Bottom Control Deck Helpers

    private var isDraggingBottomDeck: Bool {
        abs(bottomDeckDragOffset) > 1.0
    }

    private var sheetGrabber: some View {
        ZStack {
            Capsule()
                .fill(
                    isDraggingBottomDeck
                        ? iRelocTheme.primary.opacity(0.65)
                        : iRelocTheme.outlineVariant.opacity(0.75)
                )
                .frame(width: isDraggingBottomDeck ? 46 : 36, height: isDraggingBottomDeck ? 5 : 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 22)
        .contentShape(Rectangle())
        .onTapGesture {
            toggleBottomDeckDetent()
        }
        .gesture(bottomDeckDragGesture)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isDraggingBottomDeck)
    }

    private func toggleBottomDeckDetent() {
        iRelocTheme.hapticLight()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            bottomDeckDragOffset = 0
            isBottomDeckCollapsed.toggle()
        }
    }

    private var bottomDeckDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                let dy = value.translation.height
                let dx = value.translation.width
                if bottomDeckDragOffset == 0 && abs(dx) > abs(dy) * 0.9 {
                    return
                }
                let damped: CGFloat
                if !isBottomDeckCollapsed {
                    if dy >= 0 {
                        damped = 78.0 * (1.0 - exp(-dy / 110.0))
                    } else {
                        damped = -22.0 * (1.0 - exp(dy / 70.0))
                    }
                } else {
                    if dy <= 0 {
                        damped = -78.0 * (1.0 - exp(dy / 110.0))
                    } else {
                        damped = 20.0 * (1.0 - exp(-dy / 70.0))
                    }
                }
                bottomDeckDragOffset = damped
            }
            .onEnded { value in
                let dy = value.translation.height
                let predictedY = value.predictedEndTranslation.height
                let shouldToggle: Bool
                if !isBottomDeckCollapsed {
                    shouldToggle = dy > 44 || predictedY > 96
                } else {
                    shouldToggle = dy < -40 || predictedY < -88
                }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.84)) {
                    bottomDeckDragOffset = 0
                    if shouldToggle {
                        iRelocTheme.hapticLight()
                        isBottomDeckCollapsed.toggle()
                    }
                }
            }
    }

    private struct BottomDeckInteractiveModifier: ViewModifier {
        let dragOffset: CGFloat
        let isCollapsed: Bool

        func body(content: Content) -> some View {
            let progress = min(1.0, abs(dragOffset) / 80.0)
            let scale = 1.0 - progress * 0.015
            return content
                .background {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Color.clear)
                        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .onTapGesture {}
                }
                .scaleEffect(x: scale, y: scale, anchor: .bottom)
                .offset(y: dragOffset)
                .animation(.spring(response: 0.36, dampingFraction: 0.84), value: isCollapsed)
        }
    }

    private var statusBannerAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.20)
            : .spring(response: 0.36, dampingFraction: 0.84)
    }

    private var activeStatusBannerAnimationKey: String {
        let showDistant = !isBottomDeckCollapsed && (!isRouteMode || viewModel.plannedRoutePoints.count >= 2)
        return statusBannerStateKey(showDistantWarning: showDistant)
    }

    private var statusBannerTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)),
            removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .bottom))
        )
    }

    private func statusBannerStateKey(showDistantWarning: Bool) -> String {
        if viewModel.locationAuthorizationStatus == .denied || viewModel.locationAuthorizationStatus == .restricted {
            return "denied"
        } else if viewModel.isLocationReducedAccuracy {
            return "reduced"
        } else if viewModel.snapshot.isRunning {
            return "running-\(viewModel.injectionPhase)-\(viewModel.needsLocationServiceRefresh)"
        } else if viewModel.isRestoringRealLocation {
            return "restoring-\(viewModel.needsRestoreLocationRefresh)"
        } else if viewModel.realLocationRestoredNotice && !isRouteMode && !isJoystickMode {
            return "restored"
        } else if let err = viewModel.snapshot.lastError {
            return "error-\(err)"
        } else if showDistantWarning,
                  viewModel.isInspectedLocationDistant,
                  viewModel.distanceFromRealLocationMeters != nil {
            return "distant"
        }
        return "none"
    }

    @ViewBuilder
    private func sharedSessionStatusBanners(showDistantWarning: Bool) -> some View {
        let bannerKey = statusBannerStateKey(showDistantWarning: showDistantWarning)
        if bannerKey != "none" {
            ZStack {
                Group {
                    if viewModel.locationAuthorizationStatus == .denied || viewModel.locationAuthorizationStatus == .restricted {
                        HStack(spacing: 8) {
                            Image(systemName: "location.slash.fill")
                                .foregroundStyle(iRelocTheme.error)
                            Text(L10n.tr("map.permission.denied"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(iRelocTheme.onSurface)
                            Spacer()
                            Button(L10n.tr("common.enable")) {
                                viewModel.openAppSettings()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(iRelocTheme.crimson, in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .padding(10)
                        .background(iRelocTheme.crimson.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else if viewModel.isLocationReducedAccuracy {
                        HStack(spacing: 8) {
                            Image(systemName: "scope")
                                .foregroundStyle(iRelocTheme.amberSolid)
                            Text(L10n.tr("map.permission.reduced"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(iRelocTheme.onSurface)
                            Spacer()
                            Button(L10n.tr("common.enable")) {
                                viewModel.openAppSettings()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(iRelocTheme.amberSolid, in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .padding(10)
                        .background(iRelocTheme.amberSolid.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else if viewModel.snapshot.isRunning {
                        liveTriggerStatusBanner
                    } else if viewModel.isRestoringRealLocation {
                        restoreLocationStatusBanner
                    } else if viewModel.realLocationRestoredNotice && !isRouteMode && !isJoystickMode {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(iRelocTheme.tertiary)
                            Text(L10n.tr("map.restored.notice"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(iRelocTheme.tertiary)
                            Spacer()
                        }
                        .padding(10)
                        .background(iRelocTheme.routeGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else if let err = viewModel.snapshot.lastError {
                        Text(L10n.format("map.last_error", err))
                            .font(.caption)
                            .foregroundStyle(iRelocTheme.error)
                            .lineLimit(2)
                    } else if showDistantWarning,
                              viewModel.isInspectedLocationDistant,
                              let distMeters = viewModel.distanceFromRealLocationMeters {
                        distantLocationWarningBanner(distMeters)
                    }
                }
                .id(bannerKey)
                .transition(statusBannerTransition)
            }
            .animation(statusBannerAnimation, value: bannerKey)
            .transition(statusBannerTransition)
        }
    }

    private func travelModeChipRow(
        selectedPreset: RouteTransportPreset?,
        onSelect: @escaping (RouteTransportPreset) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            ForEach(RouteTransportPreset.allCases) { preset in
                let selected = selectedPreset == preset
                Button {
                    iRelocTheme.hapticLight()
                    onSelect(preset)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: preset.systemImage)
                            .font(.system(size: 12, weight: .semibold))
                        Text(preset.title)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 4)
                    .background(
                        selected ? iRelocTheme.skyBlue.opacity(0.12) : iRelocTheme.cardSurface,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            selected ? iRelocTheme.cobaltBlue : iRelocTheme.outlineVariant.opacity(0.45),
                            lineWidth: 0.9
                        )
                    )
                    .foregroundStyle(selected ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Bottom Fixed Location Card

    private var fixedLocationCard: some View {
        VStack(alignment: .leading, spacing: isBottomDeckCollapsed ? 10 : 14) {
            sheetGrabber

            if !isBottomDeckCollapsed {
                modeTogglePill

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 10) {
                            Button {
                                iRelocTheme.hapticLight()
                                cameraTarget = viewModel.pendingMapCoordinate ?? viewModel.activeMapCoordinate
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(L10n.tr("map.pin.active"))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(iRelocTheme.onSurfaceVariant)

                                        if let distMeters = viewModel.distanceFromRealLocationMeters {
                                            distanceFromRealPill(distMeters)
                                        }
                                    }

                                    Text(viewModel.selectedPlaceName)
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(iRelocTheme.onSurface)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            HStack(spacing: 8) {
                                Button {
                                    iRelocTheme.hapticLight()
                                    viewModel.toggleFavoriteForInspected()
                                } label: {
                                    Image(systemName: viewModel.isCurrentInspectedFavorite ? "star.fill" : "star")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(viewModel.isCurrentInspectedFavorite ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)
                                        .frame(width: 34, height: 34)
                                        .background(
                                            viewModel.isCurrentInspectedFavorite ? iRelocTheme.skyBlue.opacity(0.16) : iRelocTheme.cardSurface,
                                            in: Circle()
                                        )
                                        .overlay(
                                            Circle().strokeBorder(
                                                viewModel.isCurrentInspectedFavorite
                                                    ? iRelocTheme.cobaltBlue.opacity(0.32)
                                                    : iRelocTheme.outlineVariant.opacity(0.50),
                                                lineWidth: 0.85
                                            )
                                        )
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)

                                if viewModel.pendingLocation != nil {
                                    Button {
                                        iRelocTheme.hapticLight()
                                        viewModel.clearPendingSelection()
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                                            .frame(width: 34, height: 34)
                                            .background(iRelocTheme.cardSurface, in: Circle())
                                            .overlay(
                                                Circle().strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
                                            )
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Button {
                            iRelocTheme.hapticLight()
                            cameraTarget = viewModel.pendingMapCoordinate ?? viewModel.activeMapCoordinate
                        } label: {
                            let hasAddress = !viewModel.selectedPlaceAddress.isEmpty
                            Text(
                                hasAddress
                                    ? viewModel.selectedPlaceAddress
                                    : String(format: "%.5f, %.5f", viewModel.inspectedLocation.latitude, viewModel.inspectedLocation.longitude)
                            )
                            .font(.subheadline)
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .environment(\.layoutDirection, hasAddress ? (L10n.isRTL ? .rightToLeft : .leftToRight) : .leftToRight)
                        }
                        .buttonStyle(.plain)
                    }

                    // Compact Telemetry Row: Altitude + Copyable Coordinates
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            if viewModel.isResolvingAltitude {
                                ProgressView().controlSize(.mini)
                                Text(L10n.tr("map.altitude.resolving"))
                            } else {
                                if #available(iOS 16.1, *) {
                                    Image(systemName: "mountain.2.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                } else {
                                    Image(systemName: "arrow.up.and.down")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                Text(L10n.format("map.altitude.value", viewModel.inspectedLocation.altitude))
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(iRelocTheme.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(iRelocTheme.skyBlue.opacity(0.15), in: Capsule())

                        Button {
                            let lat = viewModel.inspectedLocation.latitude
                            let lon = viewModel.inspectedLocation.longitude
                            let alt = viewModel.inspectedLocation.altitude
                            UIPasteboard.general.string = String(format: "%.6f, %.6f, %.1fm", lat, lon, alt)
                            iRelocTheme.hapticLight()
                            copiedCoordsToast = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedCoordsToast = false
                            }
                        } label: {
                            HStack(spacing: 5) {
                                let latStr = String(format: "%.4f° %@", abs(viewModel.inspectedLocation.latitude), viewModel.inspectedLocation.latitude >= 0 ? "N" : "S")
                                let lonStr = String(format: "%.4f° %@", abs(viewModel.inspectedLocation.longitude), viewModel.inspectedLocation.longitude >= 0 ? "E" : "W")
                                Text("\(latStr), \(lonStr)")
                                    .font(.caption.monospaced().monospacedDigit())
                                    .foregroundStyle(iRelocTheme.onSurface)
                                    .lineLimit(1)
                                    .environment(\.layoutDirection, .leftToRight)
                                Image(systemName: copiedCoordsToast ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(copiedCoordsToast ? iRelocTheme.tertiary : iRelocTheme.primary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(iRelocTheme.cardSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity)
            }

            sharedSessionStatusBanners(showDistantWarning: !isBottomDeckCollapsed)

            iRelocSessionActionContainer(isRunning: viewModel.snapshot.isRunning) {
                if viewModel.snapshot.isRunning && viewModel.pendingLocation != nil {
                    iRelocLiquidGlassButton(
                        title: L10n.tr("map.button.update_location"),
                        systemImage: "location.north.circle.fill"
                    ) {
                        viewModel.applyPendingLocationUpdate()
                    }
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .leading).combined(with: .opacity),
                            removal: .opacity
                        )
                    )
                }
                iRelocLiquidGlassButton(
                    title: viewModel.snapshot.isRunning
                        ? L10n.tr("map.button.stop_restore")
                        : L10n.tr("map.button.start"),
                    systemImage: viewModel.snapshot.isRunning ? "stop.circle.fill" : "scope",
                    destructive: viewModel.snapshot.isRunning,
                    disabled: !viewModel.snapshot.isRunning && !viewModel.canStartSession,
                    isBreathing: viewModel.snapshot.isRunning
                ) {
                    if viewModel.snapshot.isRunning {
                        showStopConfirm = true
                    } else {
                        viewModel.start(mode: .send)
                    }
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: viewModel.pendingLocation != nil)
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, isBottomDeckCollapsed ? 14 : 18)
        .irelocGlassCard(cornerRadius: 28, padding: 0)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .gesture(bottomDeckDragGesture)
    }

    private func distanceFromRealPill(_ meters: Double) -> some View {
        let distant = meters > 15_000.0
        return HStack(spacing: 3) {
            Image(systemName: distant ? "exclamationmark.triangle.fill" : "location.north")
                .font(.system(size: 9, weight: .bold))
            Text(RouteGeometry.formatDistance(meters))
                .monospacedDigit()
        }
        .font(.caption.weight(.medium))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(distant ? iRelocTheme.amber : iRelocTheme.onSurfaceVariant)
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(
            (distant ? iRelocTheme.amberSolid.opacity(0.15) : iRelocTheme.cardSurface),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                distant ? iRelocTheme.amberSolid.opacity(0.30) : iRelocTheme.outlineVariant.opacity(0.45),
                lineWidth: 0.7
            )
        )
    }

    private func distantLocationWarningBanner(_ meters: Double) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "airplane")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(iRelocTheme.amberSolid, in: Circle())
            Text(L10n.format("map.distant.warning", RouteGeometry.formatDistance(meters)))
                .font(.caption)
                .foregroundStyle(iRelocTheme.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.tr("map.distant.rules_button")) {
                iRelocTheme.hapticLight()
                activeSheet = .proxyRules
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(iRelocTheme.amberSolid.opacity(0.20), in: Capsule())
            .foregroundStyle(iRelocTheme.amber)
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(iRelocTheme.amberSolid.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(iRelocTheme.amberSolid.opacity(0.26), lineWidth: 0.8)
        )
    }

    // MARK: - Bottom Joystick Control Card

    private var joystickControlCard: some View {
        let selectedPreset = RouteTransportPreset.allCases.first {
            abs(viewModel.joystickSpeedMps - $0.defaultSpeedMps) < 0.35
        }
        return VStack(alignment: .leading, spacing: isBottomDeckCollapsed ? 10 : 12) {
            sheetGrabber

            if !isBottomDeckCollapsed {
                modeTogglePill

                // Start / Live Position Tonal Card
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            viewModel.isJoystickSessionActive
                                ? joystickHeaderTitle
                                : L10n.tr("joystick.card.start_coords")
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .lineLimit(1)

                        Text(viewModel.selectedPlaceName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(iRelocTheme.onSurface)
                            .lineLimit(1)

                        let live = viewModel.currentLiveCoordinateSummary
                        let lat = viewModel.isJoystickSessionActive ? live.latitude : viewModel.inspectedLocation.latitude
                        let lon = viewModel.isJoystickSessionActive ? live.longitude : viewModel.inspectedLocation.longitude
                        Text(String(format: "%.4f°%@, %.4f°%@", abs(lat), lat >= 0 ? "N" : "S", abs(lon), lon >= 0 ? "E" : "W"))
                            .font(.caption.monospaced().monospacedDigit())
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                            .lineLimit(1)
                            .environment(\.layoutDirection, .leftToRight)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 10) {
                        if viewModel.isJoystickSessionActive, let joy = viewModel.joystickProgress {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(L10n.tr("joystick.card.traveled"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                                Text(RouteGeometry.formatDistance(joy.traveledMeters))
                                    .font(.headline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(iRelocTheme.primary)
                            }
                        } else if let distMeters = viewModel.distanceFromRealLocationMeters {
                            distanceFromRealPill(distMeters)
                        }

                        Button {
                            iRelocTheme.hapticLight()
                            viewModel.toggleFavoriteForInspected()
                        } label: {
                            Image(systemName: viewModel.isCurrentInspectedFavorite ? "star.fill" : "star")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(viewModel.isCurrentInspectedFavorite ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)
                                .frame(width: 32, height: 32)
                                .background(iRelocTheme.surfaceLowest, in: Circle())
                                .overlay(Circle().strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .irelocTonalCard(cornerRadius: 18, padding: 14)

                travelModeChipRow(selectedPreset: selectedPreset) { preset in
                    viewModel.joystickSpeedMps = preset.defaultSpeedMps
                }

                // Collapsible Speed Row
                VStack(spacing: 8) {
                    HStack {
                        Text(L10n.tr("route.pace.title_compact"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        Spacer()
                        Button {
                            iRelocTheme.hapticLight()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                isJoystickSpeedDrawerExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(RouteGeometry.formatSpeedKmh(viewModel.joystickSpeedMps))
                                    .font(.caption.monospaced().monospacedDigit())
                                    .foregroundStyle(iRelocTheme.primary)
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(iRelocTheme.primary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(iRelocTheme.surfaceLowest, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.60), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if isJoystickSpeedDrawerExpanded {
                        Slider(value: $viewModel.joystickSpeedMps, in: 0.5...25.0, step: 0.2)
                            .tint(iRelocTheme.cobaltBlue)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .irelocTonalCard(cornerRadius: 18, padding: 12)
                .transition(.opacity)
            }

            sharedSessionStatusBanners(showDistantWarning: !isBottomDeckCollapsed)

            iRelocSessionActionContainer(isRunning: viewModel.isJoystickSessionActive) {
                if viewModel.isJoystickSessionActive {
                    iRelocLiquidGlassButton(
                        title: viewModel.joystickCruiseLocked ? L10n.tr("joystick.cruise.unlock") : L10n.tr("joystick.cruise.lock"),
                        systemImage: viewModel.joystickCruiseLocked ? "lock.open.fill" : "lock.fill"
                    ) {
                        viewModel.toggleJoystickCruiseLock()
                    }
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .leading).combined(with: .opacity),
                            removal: .opacity
                        )
                    )
                }
                iRelocLiquidGlassButton(
                    title: viewModel.isJoystickSessionActive
                        ? L10n.tr("map.button.stop_restore")
                        : L10n.tr("joystick.button.start"),
                    systemImage: viewModel.isJoystickSessionActive ? "stop.circle.fill" : "safari",
                    destructive: viewModel.isJoystickSessionActive,
                    disabled: !viewModel.isJoystickSessionActive && !viewModel.canStartSession,
                    isBreathing: viewModel.isJoystickSessionActive
                ) {
                    if viewModel.isJoystickSessionActive {
                        showStopConfirm = true
                    } else {
                        viewModel.startJoystickSession()
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, isBottomDeckCollapsed ? 14 : 18)
        .irelocGlassCard(cornerRadius: 28, padding: 0)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .gesture(bottomDeckDragGesture)
    }

    private var joystickHeaderTitle: String {
        if viewModel.isJoystickSessionActive, let joy = viewModel.joystickProgress {
            if joy.isWaitingForStartLock {
                return L10n.tr("joystick.status.waiting_lock")
            } else if joy.isCruiseLocked {
                return L10n.tr("joystick.status.cruising")
            } else if joy.isMoving {
                return L10n.tr("joystick.status.moving")
            } else {
                return L10n.tr("joystick.status.ready")
            }
        }
        return L10n.format("joystick.idle.title", viewModel.selectedPlaceName)
    }

    private var joystickHeaderSubtitle: String {
        if viewModel.isJoystickSessionActive, let joy = viewModel.joystickProgress {
            let heading = RouteGeometry.formatHeading(joy.headingDegrees)
            let speed = RouteGeometry.formatSpeedKmh(joy.currentSpeedMps)
            let dist = RouteGeometry.formatDistance(joy.traveledMeters)
            return "\(heading) · \(speed) · \(dist)"
        }
        return L10n.tr("joystick.idle.subtitle")
    }

    private func joystickSpeedLabel(_ mps: Double) -> String {
        let kmh = RouteGeometry.formatSpeedKmh(mps)
        if mps <= 6.5, let pace = RouteGeometry.formatPacePerKm(mps) {
            return "\(kmh) · \(pace)"
        }
        return String(format: "%@ (%.1f m/s)", kmh, mps)
    }

    // MARK: - Bottom Trajectory / Route Control Card

    @ViewBuilder
    private var routeControlCard: some View {
        let cardInner = VStack(alignment: .leading, spacing: isBottomDeckCollapsed ? 10 : 12) {
            sheetGrabber

            if !isBottomDeckCollapsed {
                modeTogglePill

                if !viewModel.isRouteSessionActive {
                    // Sub-mode Switcher: Centered-Pill Underline Tabs (Road | Freehand)
                    HStack(spacing: 0) {
                        ForEach(RouteCreationMode.allCases) { mode in
                            let selected = viewModel.routeCreationMode == mode
                            Button {
                                iRelocTheme.hapticLight()
                                selectedWaypointIndex = nil
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    viewModel.routeCreationMode = mode
                                }
                            } label: {
                                VStack(spacing: 7) {
                                    HStack(spacing: 5) {
                                        Image(systemName: mode.systemImage)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(mode.title)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(selected ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)

                                    Capsule()
                                        .fill(iRelocTheme.cobaltBlue)
                                        .frame(width: 32, height: 2)
                                        .opacity(selected ? 1 : 0)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(iRelocTheme.outlineVariant.opacity(0.40))
                            .frame(height: 0.5)
                    }
                }

                // Route Summary & Quick Actions
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill((viewModel.isRouteSessionActive ? iRelocTheme.routeGreen : iRelocTheme.skyBlue).opacity(0.15))
                            .frame(width: 36, height: 36)
                        if viewModel.isPlanningRoute {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: viewModel.isRouteSessionActive ? viewModel.routePreset.systemImage : viewModel.routeCreationMode.systemImage)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(viewModel.isRouteSessionActive ? iRelocTheme.tertiary : iRelocTheme.primary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(routeHeaderTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(iRelocTheme.onSurface)
                            .lineLimit(1)
                        Text(routeHeaderSubtitle)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if !viewModel.isRouteSessionActive {
                        HStack(spacing: 6) {
                            if viewModel.plannedRoutePoints.count >= 2 && !viewModel.isPlanningRoute {
                                routeMiniIconButton(
                                    viewModel.activeSavedRouteID != nil ? "star.fill" : "star",
                                    tint: viewModel.activeSavedRouteID != nil ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant
                                ) {
                                    saveRouteName = defaultRouteSaveName
                                    showSaveRouteAlert = true
                                }
                            }
                            if !viewModel.routeWaypoints.isEmpty || viewModel.plannedRoutePoints.count >= 2 {
                                routeMiniIconButton("arrow.uturn.backward") {
                                    selectedWaypointIndex = nil
                                    viewModel.undoLastRouteWaypoint()
                                }
                                Menu {
                                    if viewModel.plannedRoutePoints.count >= 2 || viewModel.routeWaypoints.count >= 2 {
                                        Button {
                                            iRelocTheme.hapticLight()
                                            selectedWaypointIndex = nil
                                            viewModel.reverseRouteWaypoints()
                                        } label: {
                                            Label(L10n.tr("route.action.reverse"), systemImage: "arrow.up.arrow.down")
                                        }
                                    }
                                    if viewModel.plannedRoutePoints.count >= 2 && !viewModel.isPlanningRoute {
                                        Button {
                                            saveRouteName = defaultRouteSaveName
                                            showSaveRouteAlert = true
                                        } label: {
                                            Label(L10n.tr("route.save.title"), systemImage: "star")
                                        }
                                        Button {
                                            if let url = viewModel.exportCurrentRouteToGPX(suggestedName: defaultRouteSaveName) {
                                                activeSheet = .share(SharedFileItem(url: url))
                                            }
                                        } label: {
                                            Label(L10n.tr("gpx.action.export"), systemImage: "square.and.arrow.up")
                                        }
                                    }
                                    Button {
                                        presentGPXImporter()
                                    } label: {
                                        Label(L10n.tr("gpx.action.import"), systemImage: "square.and.arrow.down")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        iRelocTheme.hapticMedium()
                                        selectedWaypointIndex = nil
                                        viewModel.clearRoute()
                                    } label: {
                                        Label(L10n.tr("common.clear"), systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                                        .frame(width: 32, height: 32)
                                        .background(iRelocTheme.cardSurface, in: Circle())
                                        .overlay(
                                            Circle().strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.8)
                                        )
                                }
                                .tint(iRelocTheme.onSurface)
                            }
                        }
                    }
                }

                if !viewModel.isRouteSessionActive {
                    if viewModel.routeCreationMode == .road {
                        routeWaypointListSection
                    } else {
                        routeFreehandStatusBox
                    }
                }

                if let notice = viewModel.routePlanningNotice, !viewModel.isRouteSessionActive {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(iRelocTheme.amberSolid)
                        Text(notice)
                            .font(.caption2)
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                            .lineLimit(2)
                    }
                }

                if viewModel.isRouteSessionActive, let prog = viewModel.trajectoryProgress {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: prog.progress)
                            .tint(prog.isPaused ? iRelocTheme.amberSolid : iRelocTheme.routeGreen)

                        routeSpeedControlRow(liveSpeedMps: prog.currentSpeedMps)
                    }
                } else {
                    travelModeChipRow(selectedPreset: viewModel.routePreset) { preset in
                        viewModel.routePreset = preset
                    }

                    routeSpeedControlRow(liveSpeedMps: nil)

                    // Loop Mode Radio + Realistic Motion Pill
                    HStack(spacing: 6) {
                        ForEach(RouteLoopMode.allCases) { loop in
                            let selected = viewModel.routeLoopMode == loop
                            Button {
                                iRelocTheme.hapticLight()
                                viewModel.routeLoopMode = loop
                            } label: {
                                Text(loop.title)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(
                                        selected ? iRelocTheme.skyBlue.opacity(0.12) : Color.clear,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? iRelocTheme.cobaltBlue : iRelocTheme.outlineVariant.opacity(0.60),
                                            lineWidth: 0.9
                                        )
                                    )
                                    .foregroundStyle(selected ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 4)

                        if let distMeters = viewModel.distanceFromRealLocationMeters {
                            distanceFromRealPill(distMeters)
                        }

                        Button {
                            iRelocTheme.hapticLight()
                            viewModel.routeRealisticMotionEnabled.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                Text(L10n.tr("route.realistic.short"))
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                viewModel.routeRealisticMotionEnabled ? iRelocTheme.skyBlue.opacity(0.12) : iRelocTheme.cardSurface.opacity(0.6),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    viewModel.routeRealisticMotionEnabled ? iRelocTheme.cobaltBlue : iRelocTheme.outlineVariant.opacity(0.60),
                                    lineWidth: 0.9
                                )
                            )
                            .foregroundStyle(viewModel.routeRealisticMotionEnabled ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            sharedSessionStatusBanners(
                showDistantWarning: !isBottomDeckCollapsed && viewModel.plannedRoutePoints.count >= 2
            )

            let isPaused = viewModel.trajectoryProgress?.isPaused ?? false
            iRelocSessionActionContainer(isRunning: viewModel.isRouteSessionActive) {
                if viewModel.isRouteSessionActive {
                    iRelocLiquidGlassButton(
                        title: isPaused ? L10n.tr("route.button.resume") : L10n.tr("route.button.pause"),
                        systemImage: isPaused ? "play.fill" : "pause.fill"
                    ) {
                        viewModel.toggleTrajectoryPause()
                    }
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .leading).combined(with: .opacity),
                            removal: .opacity
                        )
                    )
                }
                iRelocLiquidGlassButton(
                    title: viewModel.isRouteSessionActive
                        ? L10n.tr("map.button.stop_restore")
                        : (viewModel.routeCreationMode == .freehand
                            ? L10n.tr("route.freehand.start_sim")
                            : L10n.tr("route.button.start")),
                    systemImage: viewModel.isRouteSessionActive ? "stop.circle.fill" : "play.fill",
                    destructive: viewModel.isRouteSessionActive,
                    disabled: !viewModel.isRouteSessionActive && !viewModel.canStartRouteSession,
                    isBreathing: viewModel.isRouteSessionActive && !isPaused
                ) {
                    if viewModel.isRouteSessionActive {
                        showStopConfirm = true
                    } else {
                        viewModel.startRouteSession()
                    }
                }
            }
        }
        if verticalSizeClass == .compact && !isBottomDeckCollapsed {
            ScrollView(.vertical, showsIndicators: false) {
                cardInner
            }
            .frame(maxHeight: 240)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .irelocGlassCard(cornerRadius: 28, padding: 0)
        } else {
            cardInner
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, isBottomDeckCollapsed ? 14 : 18)
                .irelocGlassCard(cornerRadius: 28, padding: 0)
                .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .gesture(bottomDeckDragGesture)
        }
    }

    // MARK: - Route Waypoint Nodes List & Freehand Status

    private var routeWaypointListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.tr("route.nodes.header"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)

                Spacer()

                Button {
                    selectedWaypointIndex = nil
                    openFullScreenSearch(target: .addWaypoint)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(iRelocTheme.primary)
                        Text(L10n.tr("route.nodes.add"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(iRelocTheme.onSurface)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(iRelocTheme.surfaceLowest, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.60), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    iRelocTheme.hapticLight()
                    presentGPXImporter()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.tr("gpx.action.import_short"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(iRelocTheme.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(iRelocTheme.skyBlue.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(iRelocTheme.cobaltBlue.opacity(0.25), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
            }

            if viewModel.routeWaypoints.isEmpty {
                Button {
                    selectedWaypointIndex = nil
                    openFullScreenSearch(target: .addWaypoint)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(iRelocTheme.primary)
                        Text(L10n.tr("route.nodes.empty_hint"))
                            .font(.caption)
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        Spacer()
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(iRelocTheme.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(iRelocTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                let rowsContent = VStack(spacing: 6) {
                    ForEach(Array(viewModel.routeWaypoints.enumerated()), id: \.element.id) { idx, wp in
                        waypointNodeRow(index: idx, waypoint: wp, total: viewModel.routeWaypoints.count)
                    }
                }
                if viewModel.routeWaypoints.count > 3 {
                    ScrollView(.vertical, showsIndicators: false) {
                        rowsContent
                    }
                    .frame(maxHeight: 146)
                } else {
                    rowsContent
                }
            }
        }
    }

    private func waypointNodeRow(index: Int, waypoint: RouteWaypoint, total: Int) -> some View {
        let isStart = index == 0
        let isEnd = total >= 2 && index == total - 1
        let dotColor: Color = isStart ? iRelocTheme.routeGreen : (isEnd ? iRelocTheme.cobaltBlue : iRelocTheme.routeCyan)
        let rolePrefix: String = {
            if isStart { return L10n.tr("route.pin.start") }
            if isEnd { return L10n.tr("route.pin.end") }
            return L10n.format("route.pin.via", index)
        }()
        let isSelected = selectedWaypointIndex == index

        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)

            Text("\(rolePrefix) · \(waypoint.name)")
                .font(.subheadline)
                .foregroundStyle(isSelected ? iRelocTheme.primary : iRelocTheme.onSurface)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            if total >= 2 {
                HStack(spacing: 2) {
                    if index > 0 {
                        Button {
                            iRelocTheme.hapticLight()
                            selectedWaypointIndex = nil
                            viewModel.moveRouteWaypoints(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(iRelocTheme.onSurfaceVariant)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                    if index < total - 1 {
                        Button {
                            iRelocTheme.hapticLight()
                            selectedWaypointIndex = nil
                            viewModel.moveRouteWaypoints(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(iRelocTheme.onSurfaceVariant)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                iRelocTheme.hapticLight()
                if selectedWaypointIndex == index {
                    selectedWaypointIndex = nil
                }
                viewModel.removeRouteWaypoint(at: index)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            isSelected ? iRelocTheme.skyBlue.opacity(0.14) : iRelocTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelected ? iRelocTheme.cobaltBlue : Color.clear,
                    lineWidth: 1.2
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            iRelocTheme.hapticLight()
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedWaypointIndex = index
            }
            openFullScreenSearch(target: .replaceWaypoint(index: index, currentName: waypoint.name))
        }
    }

    private var routeFreehandStatusBox: some View {
        let hasDrawn = viewModel.plannedRoutePoints.count >= 2 && !viewModel.isFreehandDrawing
        return HStack(spacing: 8) {
            Image(systemName: hasDrawn ? "checkmark.circle.fill" : "scribble.variable")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hasDrawn ? iRelocTheme.routeGreen : iRelocTheme.primary)

            Text(
                hasDrawn
                    ? L10n.tr("route.freehand.drawn_compact")
                    : L10n.tr("route.freehand.empty_title")
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(iRelocTheme.onSurface)
            .lineLimit(1)

            Spacer(minLength: 4)

            if viewModel.canContinueFreehandRoute && !viewModel.isFreehandDrawing {
                Button {
                    iRelocTheme.hapticLight()
                    viewModel.beginFreehandDrawing(append: true)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(iRelocTheme.primary)
                        Text(L10n.tr("route.freehand.continue"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(iRelocTheme.onSurface)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(iRelocTheme.surfaceLowest, in: Capsule())
                    .overlay(Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.60), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }

            Button {
                iRelocTheme.hapticLight()
                if viewModel.isFreehandDrawing {
                    viewModel.cancelFreehandDrawing()
                } else {
                    viewModel.beginFreehandDrawing(append: false)
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: viewModel.isFreehandDrawing ? "xmark" : (hasDrawn ? "arrow.counterclockwise" : "pencil"))
                        .font(.system(size: 10, weight: .semibold))
                    Text(
                        viewModel.isFreehandDrawing
                            ? L10n.tr("route.freehand.stop_draw")
                            : (hasDrawn ? L10n.tr("route.freehand.redraw") : L10n.tr("route.freehand.start_draw"))
                    )
                    .font(.caption.weight(.medium))
                }
                .foregroundStyle(hasDrawn ? iRelocTheme.onSurfaceVariant : iRelocTheme.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(iRelocTheme.surfaceLowest, in: Capsule())
                .overlay(Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.60), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        }
        .irelocTonalCard(cornerRadius: 16, padding: 12)
    }

    private func routeMiniIconButton(_ systemName: String, tint: Color = iRelocTheme.onSurfaceVariant, action: @escaping () -> Void) -> some View {
        Button {
            iRelocTheme.hapticLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(iRelocTheme.cardSurface, in: Circle())
                .overlay(Circle().strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private func routeSpeedControlRow(liveSpeedMps: Double?) -> some View {
        let preset = viewModel.routePreset
        let isPaceMode = preset.usesPaceControl
        let displayValue: String = {
            if let liveMps = liveSpeedMps {
                return liveSpeedLabel(liveMps)
            }
            if isPaceMode, let pace = RouteGeometry.formatPacePerKm(viewModel.routeSpeedMps) {
                return pace
            }
            return RouteGeometry.formatSpeedKmh(viewModel.routeSpeedMps)
        }()
        let isExpanded = liveSpeedMps != nil || isRouteSpeedDrawerExpanded

        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                if liveSpeedMps != nil {
                    Image(systemName: "speedometer")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(iRelocTheme.tertiary)
                }
                Text(liveSpeedMps != nil ? L10n.tr("route.speed.live_label") : L10n.tr("route.pace.title_compact"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    iRelocTheme.hapticLight()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isRouteSpeedDrawerExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(displayValue)
                            .font(.caption.monospaced().monospacedDigit())
                            .foregroundStyle(iRelocTheme.primary)
                            .lineLimit(1)
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(iRelocTheme.primary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(iRelocTheme.surfaceLowest, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.60), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
            }

            if isExpanded {
                HStack(spacing: 8) {
                    routeSpeedStepButton(systemName: "minus") {
                        nudgeRouteSpeed(faster: false)
                    }
                    if isPaceMode {
                        Slider(
                            value: paceSliderBinding,
                            in: 0...(preset.paceRangeSecondsPerKm.upperBound - preset.paceRangeSecondsPerKm.lowerBound),
                            step: 5.0
                        )
                        .tint(iRelocTheme.cobaltBlue)
                    } else {
                        Slider(
                            value: kmhSliderBinding,
                            in: preset.speedRangeKmh,
                            step: preset.speedStepKmh
                        )
                        .tint(iRelocTheme.cobaltBlue)
                    }
                    routeSpeedStepButton(systemName: "plus") {
                        nudgeRouteSpeed(faster: true)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .irelocTonalCard(cornerRadius: 18, padding: 12)
    }

    private func routeSpeedStepButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button {
            iRelocTheme.hapticLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(iRelocTheme.onSurface)
                .frame(width: 24, height: 24)
                .background(iRelocTheme.surfaceLowest, in: Circle())
                .overlay(
                    Circle().strokeBorder(iRelocTheme.outlineVariant.opacity(0.55), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    /// Inverted pace slider binding for walking/running: moving right increases speed (decreases s/km).
    private var paceSliderBinding: Binding<Double> {
        let range = viewModel.routePreset.paceRangeSecondsPerKm
        let span = range.upperBound - range.lowerBound
        return Binding<Double>(
            get: {
                let currentPace = 1000.0 / max(0.3, viewModel.routeSpeedMps)
                let clamped = min(range.upperBound, max(range.lowerBound, currentPace))
                return range.upperBound - clamped
            },
            set: { newSliderValue in
                let clampedSlider = min(span, max(0.0, newSliderValue))
                let targetPace = max(30.0, range.upperBound - clampedSlider)
                viewModel.routeSpeedMps = min(50.0, max(0.3, 1000.0 / targetPace))
            }
        )
    }

    /// Clamped km/h slider binding for cycling/driving.
    private var kmhSliderBinding: Binding<Double> {
        let range = viewModel.routePreset.speedRangeKmh
        return Binding<Double>(
            get: {
                let kmh = viewModel.routeSpeedMps * 3.6
                return min(range.upperBound, max(range.lowerBound, kmh))
            },
            set: { newKmh in
                viewModel.routeSpeedMps = min(50.0, max(0.3, newKmh / 3.6))
            }
        )
    }

    private func nudgeRouteSpeed(faster: Bool) {
        let preset = viewModel.routePreset
        if preset.usesPaceControl {
            let currentPaceSec = Int((1000.0 / max(0.3, viewModel.routeSpeedMps)).rounded())
            let nextPaceSec = faster
                ? max(60, currentPaceSec - 5)
                : min(1800, currentPaceSec + 5)
            viewModel.routeSpeedMps = min(50.0, max(0.3, 1000.0 / Double(nextPaceSec)))
        } else {
            let stepKmh: Double = preset == .driving ? 5.0 : 1.0
            let currentKmh = (viewModel.routeSpeedMps * 3.6).rounded()
            let nextKmh = faster
                ? min(180.0, currentKmh + stepKmh)
                : max(2.0, currentKmh - stepKmh)
            viewModel.routeSpeedMps = min(50.0, max(0.3, nextKmh / 3.6))
        }
    }

    private var defaultRouteSaveName: String {
        if let imported = viewModel.importedRouteTitle, !imported.isEmpty {
            return imported
        }
        if viewModel.isCurrentRouteFreehand {
            return "\(L10n.tr("route.creation.freehand")) \(RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters))"
        }
        if let first = viewModel.routeWaypoints.first?.name,
           let last = viewModel.routeWaypoints.last?.name,
           first != last {
            return "\(first) → \(last)"
        }
        return "\(viewModel.routePreset.title) \(RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters))"
    }

    private var routeGoalSummaryLabel: String {
        switch viewModel.routeStopGoalKind {
        case .none:
            return L10n.tr("route.goal.chip.none")
        case .distance:
            return L10n.format("route.goal.chip.distance", viewModel.routeTargetDistanceKm)
        case .laps:
            return L10n.format("route.goal.chip.laps", viewModel.routeTargetLaps)
        }
    }

    private var routeHeaderTitle: String {
        if viewModel.isRouteSessionActive, let prog = viewModel.trajectoryProgress {
            if prog.isCompleted {
                return L10n.tr("route.status.completed")
            } else if prog.isPaused {
                return L10n.tr("route.status.paused")
            } else if prog.isWaitingForStartLock {
                return prog.cumulativeTraveledMeters > 1.0
                    ? L10n.tr("route.status.waiting_relock")
                    : L10n.tr("route.status.waiting_lock")
            } else if prog.isBriefStopping {
                return L10n.tr("route.status.brief_stop")
            } else if let maxLaps = prog.targetLaps, viewModel.routeLoopMode != .once {
                return L10n.format("route.status.moving_lap_goal", prog.lapCount, maxLaps)
            } else if viewModel.routeLoopMode != .once {
                return L10n.format("route.status.moving_lap", prog.lapCount)
            } else {
                return L10n.tr("route.status.moving")
            }
        }
        if viewModel.isPlanningRoute {
            return L10n.tr("route.planning.calculating")
        }
        if viewModel.isFreehandDrawing {
            return L10n.tr("route.freehand.drawing_title")
        }
        if viewModel.isCurrentRouteFreehand {
            if viewModel.plannedRoutePoints.count >= 2 {
                if let imported = viewModel.importedRouteTitle, !imported.isEmpty {
                    return "\(imported) · \(RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters))"
                }
                let key = viewModel.routeLoopMode == .loop
                    ? "route.freehand.ready_loop_title"
                    : "route.freehand.ready_title"
                return L10n.format(key, RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters))
            }
            return L10n.tr("route.freehand.empty_title")
        }
        switch viewModel.routeWaypoints.count {
        case 0:
            return L10n.tr("route.planning.empty_title")
        case 1:
            return L10n.tr("route.planning.need_end_title")
        default:
            return L10n.format("route.planning.ready_title", RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters))
        }
    }

    private var routeHeaderSubtitle: String {
        if viewModel.isRouteSessionActive, let prog = viewModel.trajectoryProgress {
            let pct = Int((prog.progress * 100).rounded())
            let speedForETA = max(prog.currentSpeedMps, viewModel.routeSpeedMps)
            if let goalDist = prog.targetTotalDistanceMeters, goalDist > 0 {
                let traveled = RouteGeometry.formatDistance(prog.cumulativeTraveledMeters)
                let target = RouteGeometry.formatDistance(goalDist)
                let rem = max(0, goalDist - prog.cumulativeTraveledMeters)
                let eta = prog.isCompleted ? L10n.tr("route.eta.done") : RouteGeometry.formatETA(seconds: rem / max(0.3, speedForETA))
                return "\(traveled) / \(target) · \(pct)% · ETA \(eta)"
            }
            let traveled = RouteGeometry.formatDistance(prog.traveledMeters)
            let total = RouteGeometry.formatDistance(prog.totalDistanceMeters)
            let remainingMeters = prog.isReversing ? prog.traveledMeters : max(0, prog.totalDistanceMeters - prog.traveledMeters)
            let eta = prog.isCompleted ? L10n.tr("route.eta.done") : RouteGeometry.formatETA(seconds: remainingMeters / max(0.3, speedForETA))
            return "\(traveled) / \(total) · \(pct)% · ETA \(eta)"
        }
        if viewModel.isFreehandDrawing {
            return L10n.tr("route.freehand.drawing_subtitle")
        }
        if viewModel.isCurrentRouteFreehand {
            if viewModel.plannedRoutePoints.count >= 2 {
                let eta = RouteGeometry.formatETA(seconds: viewModel.plannedRouteDistanceMeters / max(0.3, viewModel.routeSpeedMps))
                return L10n.format("route.freehand.ready_subtitle", viewModel.routeLoopMode.title, eta)
            }
            return L10n.tr("route.freehand.empty_subtitle")
        }
        switch viewModel.routeWaypoints.count {
        case 0:
            return L10n.tr("route.planning.empty_subtitle")
        case 1:
            return L10n.format("route.planning.start_selected", viewModel.routeWaypoints[0].name)
        default:
            let eta = RouteGeometry.formatETA(seconds: viewModel.plannedRouteDistanceMeters / max(0.3, viewModel.routeSpeedMps))
            return L10n.format("route.planning.ready_subtitle", viewModel.routeWaypoints.count, eta)
        }
    }

    private var configuredSpeedLabel: String {
        let mps = viewModel.routeSpeedMps
        let kmh = RouteGeometry.formatSpeedKmh(mps)
        if (viewModel.routePreset == .running || viewModel.routePreset == .walking),
           let pace = RouteGeometry.formatPacePerKm(mps) {
            return "\(kmh) · \(pace)"
        }
        return String(format: "%@ (%.1f m/s)", kmh, mps)
    }

    private func liveSpeedLabel(_ mps: Double) -> String {
        let kmh = RouteGeometry.formatSpeedKmh(mps)
        if (viewModel.routePreset == .running || viewModel.routePreset == .walking),
           let pace = RouteGeometry.formatPacePerKm(mps) {
            return "\(kmh) · \(pace)"
        }
        return kmh
    }

    @ViewBuilder
    private var restoreLocationStatusBanner: some View {
        if viewModel.needsRestoreLocationRefresh {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundStyle(iRelocTheme.amberSolid)
                    Text(L10n.tr("map.restore.banner.stale"))
                        .font(.caption)
                        .foregroundStyle(iRelocTheme.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    iRelocTheme.hapticMedium()
                    viewModel.launchOneTapRestoreRefresh()
                } label: {
                    Label(L10n.tr("map.restore.banner.button"), systemImage: "pip.enter")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(iRelocTheme.amberSolid, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(iRelocTheme.amberSolid.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.amberSolid.opacity(0.28), lineWidth: 0.85)
            )
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.tr("map.restore.banner.working"))
                    .font(.caption)
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(L10n.tr("map.restore.banner.refresh_now")) {
                    iRelocTheme.hapticLight()
                    viewModel.launchOneTapRestoreRefresh()
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(iRelocTheme.surfaceLowest, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.55), lineWidth: 0.8)
                )
                .foregroundStyle(iRelocTheme.primary)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(iRelocTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
            )
        }
    }

    @ViewBuilder
    private var liveTriggerStatusBanner: some View {
        switch viewModel.injectionPhase {
        case .activeConfirmed:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(iRelocTheme.tertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("map.live.confirmed.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(iRelocTheme.tertiary)
                    Text(L10n.tr("map.live.confirmed.subtitle"))
                        .font(.caption2)
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(iRelocTheme.routeGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.routeGreen.opacity(0.28), lineWidth: 0.85)
            )

        case .injectingPendingLock where viewModel.needsLocationServiceRefresh,
             .waitingSubscription where viewModel.needsLocationServiceRefresh:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "bolt.circle.fill")
                        .foregroundStyle(iRelocTheme.amberSolid)
                    Text(
                        viewModel.injectionPhase == .waitingSubscription
                            ? L10n.tr("map.live.waiting_sub.detail")
                            : (viewModel.isDistantFromRealLocation
                                ? L10n.tr("map.live.pending_lock.distant_detail")
                                : L10n.tr("map.live.pending_lock.detail"))
                    )
                    .font(.caption)
                    .foregroundStyle(iRelocTheme.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Button {
                        iRelocTheme.hapticMedium()
                        viewModel.launchOneTapLocationRefresh()
                    } label: {
                        Label(L10n.tr("map.live.refresh_button"), systemImage: "pip.enter")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(iRelocTheme.amberSolid, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Button {
                        iRelocTheme.hapticLight()
                        viewModel.retryAutoLock()
                    } label: {
                        Text(L10n.tr("common.retry"))
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(iRelocTheme.surfaceLowest, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.55), lineWidth: 0.8)
                            )
                            .foregroundStyle(iRelocTheme.onSurface)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .background(iRelocTheme.amberSolid.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.amberSolid.opacity(0.28), lineWidth: 0.85)
            )

        default:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(iRelocTheme.primary)
                Text(
                    viewModel.injectionPhase == .connecting
                        ? L10n.tr("map.live.connecting")
                        : (viewModel.injectionPhase == .waitingSubscription
                            ? L10n.tr("map.live.waking_sub")
                            : L10n.tr("map.live.injecting"))
                )
                .font(.caption)
                .foregroundStyle(iRelocTheme.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if viewModel.snapshot.authenticated {
                    Button(L10n.tr("map.live.force_refresh")) {
                        iRelocTheme.hapticLight()
                        viewModel.launchOneTapLocationRefresh()
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(iRelocTheme.surfaceLowest, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(iRelocTheme.outlineVariant.opacity(0.55), lineWidth: 0.8)
                    )
                    .foregroundStyle(iRelocTheme.primary)
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(iRelocTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
            )
        }
    }

    // MARK: - Real Location Locate Helpers

    private func beginLocateRealLocation() {
        if let cachedWGS = cachedRealLocationWGS,
           let updatedAt = cachedRealLocationAt,
           abs(updatedAt.timeIntervalSinceNow) < realLocationCacheTTL {
            cancelPendingRealLocation()
            cameraTarget = viewModel.toMapCoordinate(cachedWGS)
            return
        }
        if let latest = viewModel.coreLocation.latest,
           latest.isProducedByAccessory != true,
           abs(latest.timestamp.timeIntervalSinceNow) < realLocationCacheTTL {
            let wgs = CLLocationCoordinate2D(latitude: latest.latitude, longitude: latest.longitude)
            cachedRealLocationWGS = wgs
            cachedRealLocationAt = latest.timestamp
            cancelPendingRealLocation()
            cameraTarget = viewModel.toMapCoordinate(wgs)
            return
        }

        let status = viewModel.locationAuthorizationStatus
        if status == .denied || status == .restricted {
            cancelPendingRealLocation()
            viewModel.openAppSettings()
            return
        }
        realLocationTimeoutWorkItem?.cancel()
        pendingFlyToRealLocation = true
        viewModel.coreLocation.requestOneShot()

        let work = DispatchWorkItem {
            guard pendingFlyToRealLocation else { return }
            finishRealLocationFallbackIfNeeded()
        }
        realLocationTimeoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: work)
    }

    private func completeFlyToRealLocation(with wgsCoord: CLLocationCoordinate2D) {
        realLocationTimeoutWorkItem?.cancel()
        realLocationTimeoutWorkItem = nil
        pendingFlyToRealLocation = false
        cachedRealLocationWGS = wgsCoord
        cachedRealLocationAt = Date()
        cameraTarget = viewModel.toMapCoordinate(wgsCoord)
        iRelocTheme.hapticSuccess()
    }

    private func finishRealLocationFallbackIfNeeded() {
        realLocationTimeoutWorkItem?.cancel()
        realLocationTimeoutWorkItem = nil
        pendingFlyToRealLocation = false
        if let real = viewModel.coreLocation.latest, real.isProducedByAccessory != true {
            let wgs = CLLocationCoordinate2D(latitude: real.latitude, longitude: real.longitude)
            cachedRealLocationWGS = wgs
            cachedRealLocationAt = real.timestamp
            cameraTarget = viewModel.toMapCoordinate(wgs)
        }
    }

    private func cancelPendingRealLocation() {
        realLocationTimeoutWorkItem?.cancel()
        realLocationTimeoutWorkItem = nil
        pendingFlyToRealLocation = false
    }

    // MARK: - Map Tap Action

    private func handleMapTap(_ coord: CLLocationCoordinate2D) {
        selectedWaypointIndex = nil
        iRelocTheme.hapticLight()
        if isRouteMode {
            guard !viewModel.isRouteSessionActive else { return }
            if viewModel.routeCreationMode == .freehand {
                return
            }
            viewModel.addRouteWaypoint(fromMapCoordinate: coord)
        } else if viewModel.isJoystickSessionActive {
            return
        } else {
            viewModel.selectLocationFromMap(coord)
        }
    }
}

// MARK: - Interactive MKMapView Wrapper

private final class MKFreehandHostView: UIView {
    let mapView = MKMapView(frame: .zero)
    let freehandOverlay = FreehandDrawingOverlayView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        freehandOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(mapView)
        addSubview(freehandOverlay)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mapView.frame = bounds
        freehandOverlay.frame = bounds
    }
}

private final class HeadingPuckAnnotationView: MKAnnotationView {
    private let rotatableContainer = UIView()
    private let pointerTipLayer = CAShapeLayer()
    private let badge = UIView()
    private let coreGradient = CAGradientLayer()
    private let sheenLayer = CAGradientLayer()
    private let arrowIcon = UIImageView()
    private var hasAppliedInitialHeading = false

    private static let arrowSymbolConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .bold)

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 46, height: 46)
        centerOffset = .zero
        canShowCallout = false
        displayPriority = .required
        collisionMode = .none

        rotatableContainer.frame = bounds
        rotatableContainer.isUserInteractionEnabled = false
        addSubview(rotatableContainer)

        let tipPath = UIBezierPath()
        tipPath.move(to: CGPoint(x: 23, y: 0.5))
        tipPath.addLine(to: CGPoint(x: 17.5, y: 10.5))
        tipPath.addLine(to: CGPoint(x: 28.5, y: 10.5))
        tipPath.close()
        pointerTipLayer.path = tipPath.cgPath
        pointerTipLayer.strokeColor = UIColor.white.cgColor
        pointerTipLayer.lineWidth = 1.6
        pointerTipLayer.lineJoin = .round
        rotatableContainer.layer.addSublayer(pointerTipLayer)

        badge.frame = CGRect(x: 7, y: 7, width: 32, height: 32)
        badge.layer.cornerRadius = 16
        badge.layer.borderWidth = 2.5
        badge.layer.borderColor = UIColor.white.cgColor
        badge.layer.shadowColor = UIColor(iRelocTheme.deepCobalt).cgColor
        badge.layer.shadowOpacity = 0.34
        badge.layer.shadowRadius = 7
        badge.layer.shadowOffset = CGSize(width: 0, height: 4)
        rotatableContainer.addSubview(badge)

        coreGradient.frame = badge.bounds
        coreGradient.cornerRadius = 16
        coreGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        coreGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        badge.layer.addSublayer(coreGradient)

        sheenLayer.frame = CGRect(x: 4, y: 2, width: 24, height: 12)
        sheenLayer.cornerRadius = 6
        sheenLayer.colors = [
            UIColor.white.withAlphaComponent(0.45).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor
        ]
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        badge.layer.addSublayer(sheenLayer)

        arrowIcon.image = UIImage(systemName: "location.north.fill", withConfiguration: Self.arrowSymbolConfig)
        arrowIcon.tintColor = .white
        arrowIcon.contentMode = .center
        arrowIcon.frame = badge.bounds
        badge.addSubview(arrowIcon)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(headingDegrees: Double, mapHeading: CLLocationDirection, isRunning: Bool, animated: Bool) {
        if isRunning {
            coreGradient.colors = [
                UIColor(iRelocTheme.routeGreen).cgColor,
                UIColor(red: 0.05, green: 0.56, blue: 0.40, alpha: 1.0).cgColor
            ]
            pointerTipLayer.fillColor = UIColor(iRelocTheme.routeGreen).cgColor
        } else {
            coreGradient.colors = [
                UIColor(iRelocTheme.skyBlue).cgColor,
                UIColor(iRelocTheme.cobaltBlue).cgColor,
                UIColor(iRelocTheme.deepCobalt).cgColor
            ]
            pointerTipLayer.fillColor = UIColor(iRelocTheme.cobaltBlue).cgColor
        }

        guard headingDegrees.isFinite else { return }
        let relativeDeg = headingDegrees - (mapHeading.isFinite ? mapHeading : 0.0)
        let norm = (relativeDeg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let radians = CGFloat(norm * .pi / 180.0)
        let shouldAnimate = animated && hasAppliedInitialHeading
        hasAppliedInitialHeading = true
        if shouldAnimate {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
                self.rotatableContainer.transform = CGAffineTransform(rotationAngle: radians)
            }
        } else {
            rotatableContainer.transform = CGAffineTransform(rotationAngle: radians)
        }
    }
}

private final class RealLocationPulseAnnotationView: MKAnnotationView {
    private let pulseView = RealLocationPulseView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        centerOffset = .zero
        canShowCallout = false
        isUserInteractionEnabled = false
        displayPriority = .required
        collisionMode = .none
        pulseView.frame = bounds
        pulseView.setAnimating(true)
        addSubview(pulseView)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        pulseView.setAnimating(true)
    }
}

private final class PendingPinAnnotationView: MKAnnotationView {
    private let pinView = PendingTargetPinView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 48, height: 56)
        centerOffset = CGPoint(x: 0, y: -PendingTargetPinView.tipVerticalOffset)
        canShowCallout = false
        displayPriority = .required
        collisionMode = .none
        pinView.frame = bounds
        pinView.setAnimating(true)
        addSubview(pinView)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func playDropAnimation() {
        pinView.setAnimating(true)
        pinView.playDropAnimation()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        pinView.setAnimating(true)
    }
}

private struct InteractiveMKMapView: UIViewRepresentable {
    let activeCoordinate: CLLocationCoordinate2D
    var activeHeadingDegrees: Double? = nil
    let isSessionRunning: Bool
    let pendingCoordinate: CLLocationCoordinate2D?
    var realLocationCoordinate: CLLocationCoordinate2D? = nil
    var routePolyline: [CLLocationCoordinate2D] = []
    var routeWaypoints: [CLLocationCoordinate2D] = []
    var showActivePin: Bool = true
    var isFreehandDrawing: Bool = false
    var freehandHeadCoordinate: CLLocationCoordinate2D? = nil
    var freehandTailCoordinate: CLLocationCoordinate2D? = nil
    var canDragRouteWaypoints: Bool = false
    let mapStyle: MapDisplayStyle
    @Binding var cameraTarget: CLLocationCoordinate2D?
    let onTapCoordinate: (CLLocationCoordinate2D) -> Void
    var onRegionChange: ((MKCoordinateRegion) -> Void)? = nil
    var onFinishFreehandStroke: (([CLLocationCoordinate2D]) -> Void)? = nil
    var onMoveRouteWaypoint: ((Int, CLLocationCoordinate2D) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onTapCoordinate: onTapCoordinate,
            onRegionChange: onRegionChange,
            onFinishFreehandStroke: onFinishFreehandStroke,
            onMoveRouteWaypoint: onMoveRouteWaypoint
        )
    }

    func makeUIView(context: Context) -> MKFreehandHostView {
        let host = MKFreehandHostView(frame: .zero)
        let mapView = host.mapView
        mapView.delegate = context.coordinator
        mapView.showsCompass = true
        mapView.showsScale = true

        let doubleTap = UITapGestureRecognizer(target: nil, action: nil)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delegate = context.coordinator
        context.coordinator.doubleTapRecognizer = doubleTap
        mapView.addGestureRecognizer(doubleTap)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tap.require(toFail: doubleTap)
        context.coordinator.singleTapRecognizer = tap
        mapView.addGestureRecognizer(tap)

        context.coordinator.bindFreehandOverlay(host.freehandOverlay, mapView: mapView)
        context.coordinator.updateFreehandDrawing(
            isFreehandDrawing,
            head: freehandHeadCoordinate,
            tail: freehandTailCoordinate,
            on: host
        )

        applyMapStyle(to: mapView)
        context.coordinator.activeHeadingDegrees = activeHeadingDegrees

        if showActivePin {
            let activeAnn = TaggedAnnotation(kind: .active, isDirectional: activeHeadingDegrees != nil)
            activeAnn.coordinate = activeCoordinate
            activeAnn.title = L10n.tr("map.pin.active")
            mapView.addAnnotation(activeAnn)
            context.coordinator.activeAnnotation = activeAnn
        }

        context.coordinator.syncRoute(on: mapView, polyline: routePolyline, waypoints: routeWaypoints, isRunning: isSessionRunning)

        let region = MKCoordinateRegion(
            center: activeCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
        mapView.setRegion(region, animated: false)
        if let onRegionChange {
            DispatchQueue.main.async {
                onRegionChange(region)
            }
        }
        return host
    }

    func updateUIView(_ uiView: MKFreehandHostView, context: Context) {
        let mapView = uiView.mapView
        context.coordinator.onTapCoordinate = onTapCoordinate
        context.coordinator.onRegionChange = onRegionChange
        context.coordinator.onFinishFreehandStroke = onFinishFreehandStroke
        context.coordinator.onMoveRouteWaypoint = onMoveRouteWaypoint
        context.coordinator.isSessionRunning = isSessionRunning
        context.coordinator.activeHeadingDegrees = activeHeadingDegrees
        let dragChanged = context.coordinator.canDragRouteWaypoints != canDragRouteWaypoints
        context.coordinator.canDragRouteWaypoints = canDragRouteWaypoints
        if dragChanged {
            for ann in context.coordinator.routeWaypointAnnotations {
                mapView.view(for: ann)?.isDraggable = canDragRouteWaypoints
            }
        }
        context.coordinator.updateFreehandDrawing(
            isFreehandDrawing,
            head: freehandHeadCoordinate,
            tail: freehandTailCoordinate,
            on: uiView
        )

        applyMapStyle(to: mapView)

        if showActivePin {
            let wantDirectional = (activeHeadingDegrees != nil)
            if let existing = context.coordinator.activeAnnotation, existing.isDirectional != wantDirectional {
                mapView.removeAnnotation(existing)
                context.coordinator.activeAnnotation = nil
            }
            if let activeAnn = context.coordinator.activeAnnotation {
                let activeTitle = L10n.tr("map.pin.active")
                if activeAnn.title != activeTitle {
                    activeAnn.title = activeTitle
                }
                if abs(activeAnn.coordinate.latitude - activeCoordinate.latitude) > 1e-9 ||
                   abs(activeAnn.coordinate.longitude - activeCoordinate.longitude) > 1e-9 {
                    activeAnn.coordinate = activeCoordinate
                }
                if let heading = activeHeadingDegrees,
                   let puckView = mapView.view(for: activeAnn) as? HeadingPuckAnnotationView {
                    puckView.configure(
                        headingDegrees: heading,
                        mapHeading: mapView.camera.heading,
                        isRunning: isSessionRunning,
                        animated: true
                    )
                } else if let markerView = mapView.view(for: activeAnn) as? MKMarkerAnnotationView {
                    markerView.markerTintColor = isSessionRunning ? UIColor(iRelocTheme.emerald) : UIColor(iRelocTheme.accent)
                }
            } else {
                let activeAnn = TaggedAnnotation(kind: .active, isDirectional: wantDirectional)
                activeAnn.coordinate = activeCoordinate
                activeAnn.title = L10n.tr("map.pin.active")
                mapView.addAnnotation(activeAnn)
                context.coordinator.activeAnnotation = activeAnn
            }
        } else if let activeAnn = context.coordinator.activeAnnotation {
            mapView.removeAnnotation(activeAnn)
            context.coordinator.activeAnnotation = nil
        }

        if let pending = pendingCoordinate {
            let pendingTitle = L10n.tr("map.pin.pending")
            if let existing = context.coordinator.pendingAnnotation {
                if existing.title != pendingTitle {
                    existing.title = pendingTitle
                }
                if abs(existing.coordinate.latitude - pending.latitude) > 1e-9 ||
                   abs(existing.coordinate.longitude - pending.longitude) > 1e-9 {
                    existing.coordinate = pending
                    if let pendingView = mapView.view(for: existing) as? PendingPinAnnotationView {
                        pendingView.playDropAnimation()
                    }
                }
            } else {
                let ann = TaggedAnnotation(kind: .pending)
                ann.coordinate = pending
                ann.title = pendingTitle
                mapView.addAnnotation(ann)
                context.coordinator.pendingAnnotation = ann
            }
        } else if let existing = context.coordinator.pendingAnnotation {
            mapView.removeAnnotation(existing)
            context.coordinator.pendingAnnotation = nil
        }

        if let real = realLocationCoordinate {
            if let existing = context.coordinator.realLocationAnnotation {
                if abs(existing.coordinate.latitude - real.latitude) > 1e-9 ||
                   abs(existing.coordinate.longitude - real.longitude) > 1e-9 {
                    existing.coordinate = real
                }
            } else {
                let ann = RealLocationAnnotation()
                ann.coordinate = real
                mapView.addAnnotation(ann)
                context.coordinator.realLocationAnnotation = ann
            }
        } else if let existing = context.coordinator.realLocationAnnotation {
            mapView.removeAnnotation(existing)
            context.coordinator.realLocationAnnotation = nil
        }

        context.coordinator.syncRoute(on: mapView, polyline: routePolyline, waypoints: routeWaypoints, isRunning: isSessionRunning)

        if let target = cameraTarget {
            let region = MKCoordinateRegion(
                center: target,
                span: mapView.region.span.latitudeDelta > 0.25
                    ? MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                    : mapView.region.span
            )
            mapView.setRegion(region, animated: true)
            DispatchQueue.main.async {
                cameraTarget = nil
            }
        }
    }

    private func applyMapStyle(to mapView: MKMapView) {
        let targetType: MKMapType
        switch mapStyle {
        case .standard: targetType = .standard
        case .satellite: targetType = .satellite
        case .hybrid: targetType = .hybrid
        }
        if mapView.mapType != targetType {
            mapView.mapType = targetType
        }
    }

    final class RealLocationAnnotation: MKPointAnnotation {}

    final class TaggedAnnotation: MKPointAnnotation {
        enum Kind { case active, pending }
        let kind: Kind
        let isDirectional: Bool
        init(kind: Kind, isDirectional: Bool = false) {
            self.kind = kind
            self.isDirectional = isDirectional
            super.init()
        }
    }

    final class RoutePinAnnotation: MKPointAnnotation {
        enum Role {
            case start
            case via(Int)
            case end
        }
        let role: Role
        let index: Int
        init(role: Role, index: Int) {
            self.role = role
            self.index = index
            super.init()
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var onTapCoordinate: (CLLocationCoordinate2D) -> Void
        var onRegionChange: ((MKCoordinateRegion) -> Void)?
        var onFinishFreehandStroke: (([CLLocationCoordinate2D]) -> Void)?
        var onMoveRouteWaypoint: ((Int, CLLocationCoordinate2D) -> Void)?
        weak var doubleTapRecognizer: UITapGestureRecognizer?
        weak var singleTapRecognizer: UITapGestureRecognizer?
        weak var freehandOverlayView: FreehandDrawingOverlayView?
        var isSessionRunning = false
        var activeHeadingDegrees: Double?
        var canDragRouteWaypoints = false
        var activeAnnotation: TaggedAnnotation?
        var pendingAnnotation: TaggedAnnotation?
        var realLocationAnnotation: RealLocationAnnotation?
        var routeOverlay: MKPolyline?
        var routeWaypointAnnotations: [RoutePinAnnotation] = []
        var lastPolylineSignature = ""
        var lastWaypointsSignature = ""
        var lastRunningColorState = false

        private var twoFingerStartRect: MKMapRect?
        private var twoFingerAnchorPoint: MKMapPoint?
        private var twoFingerPanActive = false
        private var twoFingerPinchActive = false
        private var twoFingerScale: Double = 1.0
        private var twoFingerMidPoint: CGPoint = .zero
        private weak var activeTwoFingerPinchGesture: UIPinchGestureRecognizer?

        init(
            onTapCoordinate: @escaping (CLLocationCoordinate2D) -> Void,
            onRegionChange: ((MKCoordinateRegion) -> Void)?,
            onFinishFreehandStroke: (([CLLocationCoordinate2D]) -> Void)?,
            onMoveRouteWaypoint: ((Int, CLLocationCoordinate2D) -> Void)?
        ) {
            self.onTapCoordinate = onTapCoordinate
            self.onRegionChange = onRegionChange
            self.onFinishFreehandStroke = onFinishFreehandStroke
            self.onMoveRouteWaypoint = onMoveRouteWaypoint
        }

        private func resetTwoFingerAnchor(on mapView: MKMapView, midPoint: CGPoint) {
            twoFingerStartRect = mapView.visibleMapRect
            twoFingerAnchorPoint = MKMapPoint(mapView.convert(midPoint, toCoordinateFrom: mapView))
            twoFingerMidPoint = midPoint
            twoFingerScale = 1.0
            activeTwoFingerPinchGesture?.scale = 1.0
        }

        private func applyTwoFingerCameraTransform(on mapView: MKMapView) {
            guard let startRect = twoFingerStartRect,
                  let anchor = twoFingerAnchorPoint,
                  mapView.bounds.width > 1,
                  mapView.bounds.height > 1 else { return }

            let worldW = MKMapSize.world.width
            let worldH = MKMapSize.world.height
            let aspect = startRect.size.height / max(1.0, startRect.size.width)
            let targetW = min(worldW * 0.9, max(400.0, startRect.size.width / max(0.05, twoFingerScale)))
            let targetH = min(worldH * 0.9, max(400.0, targetW * aspect))

            let normX = Double(twoFingerMidPoint.x / mapView.bounds.width)
            let normY = Double(twoFingerMidPoint.y / mapView.bounds.height)
            var originX = anchor.x - normX * targetW
            if originX < 0 { originX += worldW }
            if originX >= worldW { originX = originX.truncatingRemainder(dividingBy: worldW) }
            let rawOriginY = anchor.y - normY * targetH
            let originY = min(max(0.0, rawOriginY), max(0.0, worldH - targetH))

            mapView.setVisibleMapRect(
                MKMapRect(x: originX, y: originY, width: targetW, height: targetH),
                animated: false
            )
        }

        func bindFreehandOverlay(_ overlay: FreehandDrawingOverlayView, mapView: MKMapView) {
            freehandOverlayView = overlay
            overlay.convertPointToCoordinate = { [weak mapView] pt in
                guard let mapView else { return kCLLocationCoordinate2DInvalid }
                return mapView.convert(pt, toCoordinateFrom: mapView)
            }
            overlay.convertCoordinateToPoint = { [weak mapView, weak overlay] coord in
                guard let mapView, let overlay else { return CGPoint(x: CGFloat.nan, y: CGFloat.nan) }
                return mapView.convert(coord, toPointTo: overlay)
            }
            overlay.onFinishStroke = { [weak self] coords in
                self?.onFinishFreehandStroke?(coords)
            }
            overlay.onTwoFingerPan = { [weak self, weak mapView] gesture in
                guard let self, let mapView, mapView.bounds.width > 1, mapView.bounds.height > 1 else { return }
                let mid = gesture.location(in: mapView)
                switch gesture.state {
                case .began:
                    let wasIdle = !self.twoFingerPanActive && !self.twoFingerPinchActive
                    self.twoFingerPanActive = true
                    if wasIdle {
                        self.resetTwoFingerAnchor(on: mapView, midPoint: mid)
                    }
                case .changed:
                    guard gesture.numberOfTouches >= 2 else { return }
                    if self.twoFingerStartRect == nil {
                        self.resetTwoFingerAnchor(on: mapView, midPoint: mid)
                    }
                    self.twoFingerMidPoint = mid
                    self.applyTwoFingerCameraTransform(on: mapView)
                case .ended, .cancelled, .failed:
                    self.twoFingerPanActive = false
                    if !self.twoFingerPinchActive {
                        self.twoFingerStartRect = nil
                        self.twoFingerAnchorPoint = nil
                        self.twoFingerScale = 1.0
                    } else {
                        self.resetTwoFingerAnchor(on: mapView, midPoint: mid)
                    }
                default:
                    break
                }
            }
            overlay.onTwoFingerPinch = { [weak self, weak mapView] gesture in
                guard let self, let mapView, mapView.bounds.width > 1, mapView.bounds.height > 1 else { return }
                self.activeTwoFingerPinchGesture = gesture
                let mid = gesture.location(in: mapView)
                switch gesture.state {
                case .began:
                    let wasIdle = !self.twoFingerPanActive && !self.twoFingerPinchActive
                    self.twoFingerPinchActive = true
                    if wasIdle {
                        self.resetTwoFingerAnchor(on: mapView, midPoint: mid)
                    }
                    self.twoFingerScale = max(0.05, Double(gesture.scale))
                case .changed:
                    guard gesture.numberOfTouches >= 2, gesture.scale > 0.05 else { return }
                    if self.twoFingerStartRect == nil {
                        self.resetTwoFingerAnchor(on: mapView, midPoint: mid)
                    }
                    self.twoFingerScale = Double(gesture.scale)
                    self.twoFingerMidPoint = mid
                    self.applyTwoFingerCameraTransform(on: mapView)
                case .ended, .cancelled, .failed:
                    self.twoFingerPinchActive = false
                    if !self.twoFingerPanActive {
                        self.twoFingerStartRect = nil
                        self.twoFingerAnchorPoint = nil
                        self.twoFingerScale = 1.0
                    } else {
                        self.resetTwoFingerAnchor(on: mapView, midPoint: mid)
                    }
                default:
                    break
                }
            }
        }

        func updateFreehandDrawing(
            _ enabled: Bool,
            head: CLLocationCoordinate2D?,
            tail: CLLocationCoordinate2D?,
            on host: MKFreehandHostView
        ) {
            let mapView = host.mapView
            host.freehandOverlay.isDrawingEnabled = enabled
            host.freehandOverlay.setContinuationEndpoints(head: head, tail: tail)
            if mapView.isScrollEnabled == enabled {
                mapView.isScrollEnabled = !enabled
            }
            if mapView.isZoomEnabled == enabled {
                mapView.isZoomEnabled = !enabled
            }
            if mapView.isRotateEnabled == enabled {
                mapView.isRotateEnabled = !enabled
            }
            if mapView.isPitchEnabled == enabled {
                mapView.isPitchEnabled = !enabled
            }
            singleTapRecognizer?.isEnabled = !enabled
            doubleTapRecognizer?.isEnabled = !enabled
        }

        private static func polylineSignature(for polyline: [CLLocationCoordinate2D]) -> String {
            guard !polyline.isEmpty else { return "" }
            var hash: UInt64 = 14695981039346656037
            let strideStep = max(1, polyline.count / 32)
            var idx = 0
            while idx < polyline.count {
                let c = polyline[idx]
                let latBits = Int64((c.latitude * 1e5).rounded())
                let lonBits = Int64((c.longitude * 1e5).rounded())
                hash = (hash ^ UInt64(bitPattern: latBits)) &* 1099511628211
                hash = (hash ^ UInt64(bitPattern: lonBits)) &* 1099511628211
                idx += strideStep
            }
            if let last = polyline.last {
                let latBits = Int64((last.latitude * 1e5).rounded())
                let lonBits = Int64((last.longitude * 1e5).rounded())
                hash = (hash ^ UInt64(bitPattern: latBits)) &* 1099511628211
                hash = (hash ^ UInt64(bitPattern: lonBits)) &* 1099511628211
            }
            return "\(polyline.count):\(hash)"
        }

        func syncRoute(
            on mapView: MKMapView,
            polyline: [CLLocationCoordinate2D],
            waypoints: [CLLocationCoordinate2D],
            isRunning: Bool
        ) {
            let polySig = Self.polylineSignature(for: polyline)
            if polySig != lastPolylineSignature || lastRunningColorState != isRunning {
                lastPolylineSignature = polySig
                lastRunningColorState = isRunning
                if let existing = routeOverlay {
                    mapView.removeOverlay(existing)
                    routeOverlay = nil
                }
                if polyline.count >= 2 {
                    let overlay = MKPolyline(coordinates: polyline, count: polyline.count)
                    mapView.addOverlay(overlay, level: .aboveRoads)
                    routeOverlay = overlay
                }
            }

            let wpSig = waypoints.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: ";")
            if wpSig != lastWaypointsSignature {
                lastWaypointsSignature = wpSig
                if !routeWaypointAnnotations.isEmpty {
                    mapView.removeAnnotations(routeWaypointAnnotations)
                    routeWaypointAnnotations.removeAll()
                }
                for (idx, coord) in waypoints.enumerated() {
                    let role: RoutePinAnnotation.Role
                    let title: String
                    if idx == 0 {
                        role = .start
                        title = L10n.tr("route.pin.start")
                    } else if idx == waypoints.count - 1 {
                        role = .end
                        title = L10n.tr("route.pin.end")
                    } else {
                        role = .via(idx)
                        title = L10n.format("route.pin.via", idx)
                    }
                    let ann = RoutePinAnnotation(role: role, index: idx)
                    ann.coordinate = coord
                    ann.title = title
                    routeWaypointAnnotations.append(ann)
                }
                if !routeWaypointAnnotations.isEmpty {
                    mapView.addAnnotations(routeWaypointAnnotations)
                }
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer === singleTapRecognizer {
                var currentView = touch.view
                while let v = currentView {
                    if v is MKAnnotationView {
                        return false
                    }
                    currentView = v.superview
                }
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Allow MKMapView's native double-tap zoom to fire alongside our guard recognizer
            // so single-tap pin placement is suppressed on double-tap zoom.
            gestureRecognizer === doubleTapRecognizer || otherGestureRecognizer === doubleTapRecognizer
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let mapView = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            onTapCoordinate(coord)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            if let overlay = freehandOverlayView, overlay.isDrawingEnabled {
                overlay.refreshAnchorOverlay()
            }
            guard let heading = activeHeadingDegrees,
                  let activeAnn = activeAnnotation,
                  let puckView = mapView.view(for: activeAnn) as? HeadingPuckAnnotationView else {
                return
            }
            puckView.configure(
                headingDegrees: heading,
                mapHeading: mapView.camera.heading,
                isRunning: isSessionRunning,
                animated: false
            )
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let region = mapView.region
            DispatchQueue.main.async { [weak self] in
                self?.onRegionChange?(region)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = isSessionRunning ? UIColor(iRelocTheme.routeGreen) : UIColor(iRelocTheme.cobaltBlue)
                renderer.lineWidth = 5.5
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let routePin = annotation as? RoutePinAnnotation {
                let id = "ireloc.route.pin"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.displayPriority = .required
                view.isDraggable = canDragRouteWaypoints
                switch routePin.role {
                case .start:
                    view.markerTintColor = UIColor(iRelocTheme.routeGreen)
                    view.glyphText = nil
                    view.glyphImage = UIImage(systemName: "flag.fill")
                case .end:
                    view.markerTintColor = UIColor(iRelocTheme.cobaltBlue)
                    view.glyphText = nil
                    view.glyphImage = UIImage(systemName: "flag.checkered")
                case .via(let number):
                    view.markerTintColor = UIColor(iRelocTheme.routeCyan)
                    view.glyphImage = nil
                    view.glyphText = "\(number)"
                }
                return view
            }
            if annotation is RealLocationAnnotation {
                let id = "ireloc.real.location"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? RealLocationPulseAnnotationView)
                    ?? RealLocationPulseAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                return view
            }
            guard let tagged = annotation as? TaggedAnnotation else { return nil }
            if tagged.kind == .active && tagged.isDirectional {
                let id = "ireloc.active.heading"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? HeadingPuckAnnotationView)
                    ?? HeadingPuckAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.configure(
                    headingDegrees: activeHeadingDegrees ?? 0.0,
                    mapHeading: mapView.camera.heading,
                    isRunning: isSessionRunning,
                    animated: false
                )
                return view
            }
            if tagged.kind == .pending {
                let id = "ireloc.pending.pin"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? PendingPinAnnotationView)
                    ?? PendingPinAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.playDropAnimation()
                return view
            }
            let id = "ireloc.active"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.displayPriority = .required
            view.markerTintColor = isSessionRunning ? UIColor(iRelocTheme.emerald) : UIColor(iRelocTheme.accent)
            view.glyphImage = UIImage(systemName: "location.fill")
            return view
        }

        func mapView(
            _ mapView: MKMapView,
            annotationView view: MKAnnotationView,
            didChange newState: MKAnnotationView.DragState,
            fromOldState oldState: MKAnnotationView.DragState
        ) {
            guard let routePin = view.annotation as? RoutePinAnnotation else { return }
            if newState == .ending {
                view.setDragState(.none, animated: true)
                onMoveRouteWaypoint?(routePin.index, routePin.coordinate)
            } else if newState == .canceling {
                view.setDragState(.none, animated: true)
            }
        }
    }
}

// MARK: - Route Goal Sheet (Target Distance / Target Laps / Brief Stops)

private struct RouteGoalSheet: View {
    @ObservedObject var viewModel: iRelocViewModel
    @Environment(\.dismiss) private var dismiss

    private let distancePresets: [Double] = [1.0, 2.0, 3.0, 5.0, 10.0]
    private let lapPresets: [Int] = [2, 3, 5, 8, 10]

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker(L10n.tr("route.goal.mode.label"), selection: $viewModel.routeStopGoalKind) {
                        ForEach(RouteStopGoalKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(L10n.tr("route.goal.section.header"))
                } footer: {
                    Text(L10n.tr("route.goal.section.footer"))
                }

                if viewModel.routeStopGoalKind == .distance {
                    Section(L10n.tr("route.goal.distance.header")) {
                        Stepper(
                            value: $viewModel.routeTargetDistanceKm,
                            in: 0.2...100.0,
                            step: 0.2
                        ) {
                            Text(L10n.format("route.goal.distance.value", viewModel.routeTargetDistanceKm))
                                .monospacedDigit()
                                .font(.headline)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(distancePresets, id: \.self) { km in
                                    let selected = abs(viewModel.routeTargetDistanceKm - km) < 0.05
                                    Button {
                                        iRelocTheme.hapticLight()
                                        viewModel.routeTargetDistanceKm = km
                                    } label: {
                                        Text(String(format: "%.0f km", km))
                                            .font(.caption.monospacedDigit().weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(selected ? iRelocTheme.accent : Color.secondary.opacity(0.14), in: Capsule())
                                            .foregroundStyle(selected ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } else if viewModel.routeStopGoalKind == .laps {
                    Section {
                        Stepper(value: $viewModel.routeTargetLaps, in: 1...100, step: 1) {
                            Text(L10n.format("route.goal.laps.value", viewModel.routeTargetLaps))
                                .monospacedDigit()
                                .font(.headline)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(lapPresets, id: \.self) { laps in
                                    let selected = viewModel.routeTargetLaps == laps
                                    Button {
                                        iRelocTheme.hapticLight()
                                        viewModel.routeTargetLaps = laps
                                    } label: {
                                        Text(L10n.format("route.goal.laps.short", laps))
                                            .font(.caption.monospacedDigit().weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(selected ? iRelocTheme.accent : Color.secondary.opacity(0.14), in: Capsule())
                                            .foregroundStyle(selected ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text(L10n.tr("route.goal.laps.header"))
                    } footer: {
                        if viewModel.routeLoopMode == .once {
                            Text(L10n.tr("route.goal.laps.once_hint"))
                                .foregroundStyle(iRelocTheme.amber)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $viewModel.routeBriefStopsEnabled) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("route.brief_stops.title"))
                                Text(L10n.tr("route.brief_stops.subtitle"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIconBadge(systemName: "pause.circle.fill", color: iRelocTheme.amber)
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("route.goal.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(L10n.tr("common.ok"))
                }
            }
        }
    }
}

// MARK: - Free Pace & Speed Editor Sheet

private struct RoutePaceSheet: View {
    @ObservedObject var viewModel: iRelocViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var paceMinutes: Int = 5
    @State private var paceSeconds: Int = 30
    @State private var kmhText: String = ""
    @State private var isSyncingFields = false

    private var usesPace: Bool {
        viewModel.routePreset.usesPaceControl
    }

    private var totalPaceSeconds: Int {
        max(60, min(1800, paceMinutes * 60 + paceSeconds))
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    VStack(spacing: 6) {
                        if usesPace {
                            Text(RouteGeometry.formatPaceSeconds(totalPaceSeconds))
                                .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(iRelocTheme.accent)
                            Text(RouteGeometry.formatSpeedKmh(viewModel.routeSpeedMps))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text(RouteGeometry.formatSpeedKmh(viewModel.routeSpeedMps))
                                .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(iRelocTheme.accent)
                            Text(String(format: "%.1f m/s", viewModel.routeSpeedMps))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if viewModel.plannedRouteDistanceMeters >= 10.0 {
                            let eta = RouteGeometry.formatETA(
                                seconds: viewModel.plannedRouteDistanceMeters / max(0.3, viewModel.routeSpeedMps)
                            )
                            Text("\(RouteGeometry.formatDistance(viewModel.plannedRouteDistanceMeters)) · \(eta)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }

                if usesPace {
                    Section(L10n.tr("route.pace.custom_header")) {
                        HStack(spacing: 12) {
                            Stepper(value: $paceMinutes, in: 1...30) {
                                HStack {
                                    Text(L10n.tr("route.pace.minutes"))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(paceMinutes)'")
                                        .font(.headline.monospacedDigit())
                                }
                            }
                        }

                        HStack(spacing: 12) {
                            Stepper(value: $paceSeconds, in: 0...59) {
                                HStack {
                                    Text(L10n.tr("route.pace.seconds"))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(String(format: "%02d\"", paceSeconds))
                                        .font(.headline.monospacedDigit())
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            paceNudgeChip(label: "+10s", deltaSeconds: 10)
                            paceNudgeChip(label: "+5s", deltaSeconds: 5)
                            paceNudgeChip(label: "-5s", deltaSeconds: -5)
                            paceNudgeChip(label: "-10s", deltaSeconds: -10)
                        }
                        .padding(.vertical, 2)
                    }

                    Section(L10n.tr("route.pace.presets_header")) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 8)], spacing: 8) {
                            ForEach(viewModel.routePreset.quickPacePresetsSeconds, id: \.self) { sec in
                                let selected = abs(totalPaceSeconds - sec) <= 1
                                Button {
                                    iRelocTheme.hapticLight()
                                    applyPaceSeconds(sec)
                                } label: {
                                    Text(RouteGeometry.formatPaceSeconds(sec))
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 7)
                                        .background(selected ? iRelocTheme.accent : Color.secondary.opacity(0.13), in: Capsule())
                                        .foregroundStyle(selected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section(L10n.tr("route.pace.kmh_header")) {
                    HStack(spacing: 10) {
                        TextField("km/h", text: $kmhText)
                            .keyboardType(.decimalPad)
                            .font(.body.monospacedDigit())
                            .onSubmit { applyKmhInput() }
                        Text("km/h")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button(L10n.tr("common.apply")) {
                            iRelocTheme.hapticLight()
                            applyKmhInput()
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(iRelocTheme.accent, in: Capsule())
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                    }

                    if !usesPace {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                            ForEach(viewModel.routePreset.quickSpeedPresetsKmh, id: \.self) { kmh in
                                let selected = abs(viewModel.routeSpeedMps * 3.6 - kmh) < 0.6
                                Button {
                                    iRelocTheme.hapticLight()
                                    applySpeedKmh(kmh)
                                } label: {
                                    Text(String(format: "%.0f km/h", kmh))
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 7)
                                        .background(selected ? iRelocTheme.accent : Color.secondary.opacity(0.13), in: Capsule())
                                        .foregroundStyle(selected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(usesPace ? L10n.tr("route.pace.sheet_title") : L10n.tr("route.speed.sheet_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        applyKmhInputIfEdited()
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(L10n.tr("common.ok"))
                }
            }
            .onAppear {
                syncFromViewModel()
            }
            .irelocOnChange(of: paceMinutes) { _ in
                guard !isSyncingFields else { return }
                commitPaceFields()
            }
            .irelocOnChange(of: paceSeconds) { _ in
                guard !isSyncingFields else { return }
                commitPaceFields()
            }
        }
    }

    private func paceNudgeChip(label: String, deltaSeconds: Int) -> some View {
        Button {
            iRelocTheme.hapticLight()
            applyPaceSeconds(totalPaceSeconds + deltaSeconds)
        } label: {
            Text(label)
                .font(.caption.monospacedDigit().weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.13), in: Capsule())
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }

    private func syncFromViewModel() {
        isSyncingFields = true
        let sec = max(60, min(1800, Int((1000.0 / max(0.3, viewModel.routeSpeedMps)).rounded())))
        paceMinutes = sec / 60
        paceSeconds = sec % 60
        kmhText = String(format: "%.1f", viewModel.routeSpeedMps * 3.6)
        isSyncingFields = false
    }

    private func commitPaceFields() {
        let clamped = max(60, min(1800, paceMinutes * 60 + paceSeconds))
        let mps = min(50.0, max(0.3, 1000.0 / Double(clamped)))
        viewModel.routeSpeedMps = mps
        isSyncingFields = true
        kmhText = String(format: "%.1f", mps * 3.6)
        isSyncingFields = false
    }

    private func applyPaceSeconds(_ sec: Int) {
        let clamped = max(60, min(1800, sec))
        isSyncingFields = true
        paceMinutes = clamped / 60
        paceSeconds = clamped % 60
        let mps = min(50.0, max(0.3, 1000.0 / Double(clamped)))
        viewModel.routeSpeedMps = mps
        kmhText = String(format: "%.1f", mps * 3.6)
        isSyncingFields = false
    }

    private func applySpeedKmh(_ kmh: Double) {
        let clamped = min(180.0, max(1.1, kmh))
        let mps = clamped / 3.6
        viewModel.routeSpeedMps = mps
        syncFromViewModel()
    }

    private func applyKmhInput() {
        guard let kmh = L10n.parseDouble(kmhText), kmh.isFinite else { return }
        applySpeedKmh(kmh)
    }

    private func applyKmhInputIfEdited() {
        let formattedCurrent = String(format: "%.1f", viewModel.routeSpeedMps * 3.6)
        guard kmhText.trimmingCharacters(in: .whitespacesAndNewlines) != formattedCurrent,
              let kmh = L10n.parseDouble(kmhText),
              kmh.isFinite else { return }
        applySpeedKmh(kmh)
    }
}

private enum ManualCoordinateDatum: String, CaseIterable, Identifiable {
    case wgs84
    case gcj02
    case bd09

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .wgs84: return L10n.tr("manual.datum.wgs84.short")
        case .gcj02: return L10n.tr("manual.datum.gcj02.short")
        case .bd09: return L10n.tr("manual.datum.bd09.short")
        }
    }

    var helperText: String {
        switch self {
        case .wgs84: return L10n.tr("manual.footer.hint")
        case .gcj02: return L10n.tr("manual.footer.gcj02_hint")
        case .bd09: return L10n.tr("manual.footer.bd09_hint")
        }
    }

    func convert(_ coord: CLLocationCoordinate2D, to target: ManualCoordinateDatum) -> CLLocationCoordinate2D {
        if self == target { return coord }
        let wgs = toWGS84(coord)
        switch target {
        case .wgs84:
            return wgs
        case .gcj02:
            return CoordinateTransform.wgs84ToGCJ02(lat: wgs.latitude, lon: wgs.longitude)
        case .bd09:
            return CoordinateTransform.wgs84ToBD09(lat: wgs.latitude, lon: wgs.longitude)
        }
    }

    func toWGS84(_ coord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        switch self {
        case .wgs84:
            return coord
        case .gcj02:
            return CoordinateTransform.gcj02ToWGS84(lat: coord.latitude, lon: coord.longitude)
        case .bd09:
            return CoordinateTransform.bd09ToWGS84(lat: coord.latitude, lon: coord.longitude)
        }
    }
}

private struct ManualCoordinateSheet: View {
    private enum Field: Hashable {
        case lat, lon, alt, favorite
    }

    @ObservedObject var viewModel: iRelocViewModel
    let onApply: (CLLocationCoordinate2D) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    @State private var datum: ManualCoordinateDatum = .wgs84
    @State private var latText = ""
    @State private var lonText = ""
    @State private var altText = ""
    @State private var favoriteName = ""
    @State private var feedbackNotice: (message: String, isError: Bool)?
    @State private var isProgrammaticPairFill = false

    private var parsedCoordinate: (lat: Double, lon: Double, alt: Double, autoAltitude: Bool)? {
        guard let lat = L10n.parseDouble(latText),
              let lon = L10n.parseDouble(lonText),
              lat.isFinite, lon.isFinite,
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return nil
        }
        let trimmedAlt = altText.trimmingCharacters(in: .whitespaces)
        if trimmedAlt.isEmpty {
            return (lat, lon, viewModel.inspectedLocation.altitude, true)
        }
        guard let alt = L10n.parseDouble(trimmedAlt), alt.isFinite, (-500.0...50_000.0).contains(alt) else {
            return nil
        }
        return (lat, lon, alt, false)
    }

    private var convertedPreviewText: String {
        guard let parsed = parsedCoordinate else { return "--" }
        let targetDatum: ManualCoordinateDatum = datum == .wgs84 ? .gcj02 : .wgs84
        let label = datum == .wgs84 ? "GCJ-02" : "WGS-84"
        let converted = datum.convert(
            CLLocationCoordinate2D(latitude: parsed.lat, longitude: parsed.lon),
            to: targetDatum
        )
        return String(format: "%@ ≈ %.4f, %.4f", label, converted.latitude, converted.longitude)
    }

    private var latHemisphereUnit: String {
        if let lat = L10n.parseDouble(latText), lat < 0 {
            return "°S"
        }
        return "°N"
    }

    private var lonHemisphereUnit: String {
        if let lon = L10n.parseDouble(lonText), lon < 0 {
            return "°W"
        }
        return "°E"
    }

    var body: some View {
        ZStack {
            iRelocTheme.pageBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                stickyHeader

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        coordinatesSection
                        favoriteSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                }
            }
        }
        .onAppear {
            datum = .wgs84
            let loc = viewModel.inspectedLocation
            latText = String(format: "%.6f", loc.latitude)
            lonText = String(format: "%.6f", loc.longitude)
            altText = String(format: "%.1f", loc.altitude)
            feedbackNotice = nil
        }
        .irelocOnChange(of: latText) { newValue in
            guard !isProgrammaticPairFill else {
                isProgrammaticPairFill = false
                return
            }
            feedbackNotice = nil
            if newValue.contains(",") || newValue.contains("，") || newValue.contains(where: { $0.isWhitespace }) {
                _ = parseAndFillCoordinatePair(newValue)
            }
        }
        .irelocOnChange(of: lonText) { _ in
            feedbackNotice = nil
        }
        .irelocOnChange(of: altText) { _ in
            feedbackNotice = nil
        }
    }

    private var stickyHeader: some View {
        let isValid = parsedCoordinate != nil
        return iRelocModalHeader(title: L10n.tr("manual.title"), onDismiss: { dismiss() }) {
            Button {
                applyCoordinates()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isValid ? iRelocTheme.primary : iRelocTheme.onSurfaceVariant.opacity(0.45))
                    .frame(width: 40, height: 40)
                    .background {
                        if isValid {
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(Circle().fill(iRelocTheme.liquidGlassFill))
                        } else {
                            Circle()
                                .fill(.regularMaterial)
                                .overlay(Circle().fill(iRelocTheme.pillGlassTint))
                        }
                    }
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isValid
                                    ? iRelocTheme.cobaltBlue.opacity(0.42)
                                    : iRelocTheme.outlineVariant.opacity(0.45),
                                lineWidth: 0.9
                            )
                    )
                    .shadow(
                        color: isValid ? iRelocTheme.cobaltBlue.opacity(0.10) : .clear,
                        radius: 6,
                        y: 2
                    )
                    .animation(.easeInOut(duration: 0.20), value: isValid)
            }
            .buttonStyle(.plain)
            .disabled(!isValid)
            .accessibilityLabel(L10n.tr("common.apply"))
        }
    }

    private var coordinatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L10n.tr("manual.section.header"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        handleSmartPaste()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.caption2.weight(.semibold))
                            Text(L10n.tr("manual.smart_paste"))
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(iRelocTheme.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            Capsule()
                                .fill(iRelocTheme.surfaceLowest.opacity(0.75))
                        }
                        .overlay(
                            Capsule()
                                .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        swapLatAndLon()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.caption2.weight(.semibold))
                            Text(L10n.tr("manual.swap"))
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            Capsule()
                                .fill(iRelocTheme.surfaceLowest.opacity(0.75))
                        }
                        .overlay(
                            Capsule()
                                .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("manual.swap"))
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(ManualCoordinateDatum.allCases) { item in
                        let selected = datum == item
                        Button {
                            selectDatum(item)
                        } label: {
                            Text(item.shortTitle)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(iRelocTheme.surfaceLowest)
                                            .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                                    }
                                }
                                .foregroundStyle(selected ? iRelocTheme.onSurface : iRelocTheme.onSurfaceVariant)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(iRelocTheme.cardSurface)
                )
                .padding(8)

                Rectangle()
                    .fill(iRelocTheme.outlineVariant.opacity(0.35))
                    .frame(height: 0.5)

                coordinateInputRow(
                    label: L10n.tr("manual.lat.label"),
                    placeholder: L10n.tr("manual.lat.smart_placeholder"),
                    text: $latText,
                    unit: latHemisphereUnit,
                    field: .lat
                )

                Rectangle()
                    .fill(iRelocTheme.outlineVariant.opacity(0.35))
                    .frame(height: 0.5)

                coordinateInputRow(
                    label: L10n.tr("manual.lon.label"),
                    placeholder: L10n.tr("manual.lon.range_placeholder"),
                    text: $lonText,
                    unit: lonHemisphereUnit,
                    field: .lon
                )

                Rectangle()
                    .fill(iRelocTheme.outlineVariant.opacity(0.35))
                    .frame(height: 0.5)

                coordinateInputRow(
                    label: L10n.tr("manual.alt.label"),
                    placeholder: L10n.tr("manual.alt.auto_placeholder"),
                    text: $altText,
                    unit: "m",
                    field: .alt
                )
            }
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(iRelocTheme.surfaceLowest)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)

            VStack(alignment: .leading, spacing: 8) {
                Text(datum.helperText)
                    .font(.caption)
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)

                validationStatusChip
            }
            .padding(.horizontal, 4)
        }
    }

    private func coordinateInputRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        unit: String,
        field: Field
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(iRelocTheme.onSurfaceVariant)
                .frame(width: 48, alignment: .leading)

            TextField(placeholder, text: text)
                .font(.subheadline.monospaced().monospacedDigit())
                .foregroundStyle(iRelocTheme.onSurface)
                .keyboardType(.numbersAndPunctuation)
                .environment(\.layoutDirection, .leftToRight)
                .focused($focusedField, equals: field)

            Text(unit)
                .font(.caption.weight(.medium))
                .foregroundStyle(iRelocTheme.onSurfaceVariant)

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                    focusedField = field
                    feedbackNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(iRelocTheme.onSurfaceVariant)
                        .frame(width: 24, height: 24)
                        .background(iRelocTheme.cardSurface, in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var validationStatusChip: some View {
        let hasError: Bool
        let message: String
        if let notice = feedbackNotice {
            hasError = notice.isError
            message = notice.message
        } else if parsedCoordinate != nil {
            hasError = false
            message = L10n.tr("manual.valid.ok")
        } else {
            hasError = true
            message = L10n.tr("manual.valid.invalid")
        }

        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: hasError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(hasError ? iRelocTheme.crimson : iRelocTheme.routeGreen)
                Text(message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurface)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Text(convertedPreviewText)
                .font(.caption.monospaced().monospacedDigit())
                .foregroundStyle(iRelocTheme.onSurfaceVariant)
                .environment(\.layoutDirection, .leftToRight)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(iRelocTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(iRelocTheme.outlineVariant.opacity(0.40), lineWidth: 0.8)
        )
    }

    private var favoriteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("manual.favorite.header"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
                Spacer()
                Text(L10n.tr("manual.favorite.auto_hint"))
                    .font(.caption)
                    .foregroundStyle(iRelocTheme.onSurfaceVariant)
            }
            .padding(.horizontal, 4)

            HStack(spacing: 12) {
                Image(systemName: "bookmark.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(iRelocTheme.primary)

                TextField(L10n.tr("manual.favorite.example_placeholder"), text: $favoriteName)
                    .font(.subheadline)
                    .foregroundStyle(iRelocTheme.onSurface)
                    .focused($focusedField, equals: .favorite)

                if !favoriteName.isEmpty {
                    Button {
                        favoriteName = ""
                        focusedField = .favorite
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(iRelocTheme.onSurfaceVariant)
                            .frame(width: 24, height: 24)
                            .background(iRelocTheme.cardSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(iRelocTheme.surfaceLowest)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(iRelocTheme.outlineVariant.opacity(0.50), lineWidth: 0.85)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
        }
    }

    private func selectDatum(_ nextDatum: ManualCoordinateDatum) {
        guard nextDatum != datum else { return }
        iRelocTheme.hapticLight()
        if let lat = L10n.parseDouble(latText),
           let lon = L10n.parseDouble(lonText),
           lat.isFinite, lon.isFinite,
           (-90.0...90.0).contains(lat),
           (-180.0...180.0).contains(lon) {
            let converted = datum.convert(
                CLLocationCoordinate2D(latitude: lat, longitude: lon),
                to: nextDatum
            )
            isProgrammaticPairFill = true
            latText = String(format: "%.6f", converted.latitude)
            lonText = String(format: "%.6f", converted.longitude)
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            datum = nextDatum
        }
        feedbackNotice = nil
    }

    private func swapLatAndLon() {
        iRelocTheme.hapticLight()
        let prevLat = latText
        isProgrammaticPairFill = true
        latText = lonText
        lonText = prevLat
        feedbackNotice = nil
    }

    private func handleSmartPaste() {
        if let raw = UIPasteboard.general.string,
           parseAndFillCoordinatePair(raw) {
            iRelocTheme.hapticSuccess()
            feedbackNotice = (L10n.tr("manual.valid.pasted"), false)
        } else {
            iRelocTheme.hapticLight()
            feedbackNotice = (L10n.tr("manual.valid.clipboard_empty"), true)
        }
    }

    private func parseAndFillCoordinatePair(_ raw: String) -> Bool {
        let normalized = raw.replacingOccurrences(of: "，", with: ",")
        let nsRange = NSRange(normalized.startIndex..., in: normalized)
        guard let regex = try? NSRegularExpression(pattern: "-?\\d+(?:\\.\\d+)?") else {
            return false
        }
        let matches = regex.matches(in: normalized, range: nsRange)
        let values: [Double] = matches.compactMap { match in
            guard let range = Range(match.range, in: normalized) else { return nil }
            return Double(normalized[range])
        }
        guard values.count >= 2 else { return false }

        var a = values[0]
        var b = values[1]
        if abs(a) > 90.0 && abs(b) <= 90.0 {
            swap(&a, &b)
        }
        guard (-90.0...90.0).contains(a), (-180.0...180.0).contains(b) else {
            return false
        }

        isProgrammaticPairFill = true
        latText = String(format: "%.6f", a)
        lonText = String(format: "%.6f", b)
        if values.count >= 3, (-500.0...50_000.0).contains(values[2]) {
            altText = String(format: "%.1f", values[2])
        }
        return true
    }

    private func applyCoordinates() {
        guard let parsed = parsedCoordinate else { return }
        iRelocTheme.hapticMedium()
        let wgs = datum.toWGS84(CLLocationCoordinate2D(latitude: parsed.lat, longitude: parsed.lon))
        let trimmedName = favoriteName.trimmingCharacters(in: .whitespaces)
        if viewModel.controlMode == .route && !viewModel.isRouteSessionActive {
            if viewModel.routeCreationMode == .freehand {
                onApply(viewModel.toMapCoordinate(wgs))
            } else {
                let wpName = trimmedName.isEmpty
                    ? String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
                    : trimmedName
                viewModel.addRouteWaypointWGS(
                    RoutePoint(latitude: wgs.latitude, longitude: wgs.longitude, altitude: parsed.alt),
                    name: wpName
                )
                if let last = viewModel.routeMapWaypointCoordinates.last {
                    onApply(last)
                }
            }
            if !trimmedName.isEmpty {
                let fav = FavoriteLocation(
                    name: trimmedName,
                    latitude: wgs.latitude,
                    longitude: wgs.longitude,
                    altitude: parsed.alt
                )
                viewModel.favorites.insert(fav, at: 0)
                viewModel.store.saveFavorites(viewModel.favorites)
                if #available(iOS 16.0, *) { iRelocAppShortcuts.updateAppShortcutParameters() }
            }
        } else if viewModel.isJoystickSessionActive || viewModel.isRouteSessionActive {
            onApply(viewModel.toMapCoordinate(wgs))
        } else {
            viewModel.selectWGSLocation(
                TargetLocation(latitude: wgs.latitude, longitude: wgs.longitude, altitude: parsed.alt),
                name: trimmedName.isEmpty ? nil : trimmedName,
                resolveAltitude: parsed.autoAltitude
            )
            if !trimmedName.isEmpty {
                viewModel.saveCurrentAsFavorite(name: trimmedName)
            }
            onApply(viewModel.pendingMapCoordinate ?? viewModel.activeMapCoordinate)
        }
        dismiss()
    }
}

struct SharedFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
