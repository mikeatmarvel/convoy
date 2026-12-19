import CarPlay
import MapKit

/// Puts `CarPlayModel` on Apple's templates: a tab bar with the list of people (and the one
/// sharing control) and Apple's point of interest map. A person opens an information screen with
/// Directions, which hands off to Apple Maps. Never more than two templates deep.
@MainActor
final class CarPlayCoordinator: NSObject, CPInterfaceControllerDelegate, CPPointOfInterestTemplateDelegate {
    private let store: ConvoyStore
    private let location: LocationService
    private let interface: CPInterfaceController
    private weak var scene: CPTemplateApplicationScene?

    private let list = CPListTemplate(title: "Convoy", sections: [])
    private let map = CPPointOfInterestTemplate(title: "Sharing with you", pointsOfInterest: [], selectedIndex: NSNotFound)
    private var detail: (acct: String, template: CPInformationTemplate)?

    private var model = CarPlayModel()
    private var listShown: (model: CarPlayModel, at: Date)?
    private var mapShown: (model: CarPlayModel, at: Date)?
    private var later: Task<Void, Never>?
    private var running = false
    /// Something was tapped here, so its failure is worth an alert here.
    private var awaitingAnswer = false
    private var seenNotice: UUID?

    init(store: ConvoyStore, location: LocationService, interface: CPInterfaceController, scene: CPTemplateApplicationScene) {
        self.store = store
        self.location = location
        self.interface = interface
        self.scene = scene
    }

    func start() {
        running = true
        interface.delegate = self
        list.tabTitle = "People"
        list.tabImage = UIImage(systemName: "person.2.fill")
        map.tabTitle = "Map"
        map.tabImage = UIImage(systemName: "map.fill")
        map.pointOfInterestDelegate = self
        seenNotice = store.notice?.id
        observe()
        render(force: true)
        interface.setRootTemplate(CPTabBarTemplate(templates: [list, map]), animated: false, completion: nil)
    }

    func stop() {
        running = false
        later?.cancel()
    }

    // MARK: Keeping up with the store

    private func observe() {
        guard running else { return }
        withObservationTracking {
            model = CarPlayModel.build(store, locationAllowed: location.allowed)
            _ = store.notice
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.observe()
                self.render()
                self.showFailure()
            }
        }
    }

    /// Events show at once; everything else waits for Apple's minimum interval.
    private func render(force: Bool = false) {
        let now = Date()
        var next: [Date] = []

        if force || listShown == nil || listShown!.model.events != model.events || now.timeIntervalSince(listShown!.at) >= CarPlayModel.listRefresh {
            if force || listShown?.model != model {
                list.updateSections(sections())
                updateDetail()
                listShown = (model, now)
            }
        } else if listShown!.model != model {
            next.append(listShown!.at.addingTimeInterval(CarPlayModel.listRefresh))
        }

        if force || mapShown == nil || mapShown!.model.pinEvents != model.pinEvents || now.timeIntervalSince(mapShown!.at) >= CarPlayModel.mapRefresh {
            if force || mapShown?.model.pins != model.pins {
                updateMap()
                mapShown = (model, now)
            }
        } else if mapShown!.model.pins != model.pins {
            next.append(mapShown!.at.addingTimeInterval(CarPlayModel.mapRefresh))
        }

        later?.cancel()
        if let at = next.min() {
            later = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.1, at.timeIntervalSinceNow)))
                if !Task.isCancelled { self?.render() }
            }
        }
    }

    // MARK: List

    private var scale: CGFloat { max(1, interface.carTraitCollection.displayScale) }

    private func sections() -> [CPListSection] {
        var room = Int(CPListTemplate.maximumItemCount)
        func fit(_ items: [CPListItem]) -> [CPListItem] {
            let kept = Array(items.prefix(max(0, room)))
            room -= kept.count
            return kept
        }
        var top: [CPListItem] = []
        if let m = model.message {
            let item = CPListItem(text: m.title, detailText: m.detail, image: symbol("exclamationmark.circle.fill", "#5F6368"))
            item.isEnabled = false
            top.append(item)
        }
        if let s = model.share { top.append(shareItem(s)) }
        top += model.invites.map(inviteItem)
        var out = [CPListSection(items: fit(top))]
        if model.share != nil {
            let people = model.people.map(personItem)
            if people.isEmpty {
                let none = CPListItem(text: "No one is sharing with you", detailText: "They appear here when they start")
                none.isEnabled = false
                out.append(CPListSection(items: fit([none]), header: "Sharing with you", sectionIndexTitle: nil))
            } else {
                out.append(CPListSection(items: fit(people), header: "Sharing with you", sectionIndexTitle: nil))
            }
        }
        return out.filter { !$0.items.isEmpty }
    }

    private func shareItem(_ s: CarPlayModel.Share) -> CPListItem {
        let on = s.state == .on || s.state == .stopping
        let item = CPListItem(text: s.title, detailText: s.detail, image: symbol(on ? "stop.circle.fill" : "location.circle.fill", on ? "#C5221F" : "#1A73E8"))
        item.isEnabled = s.canStart || s.state == .on
        item.handler = { [weak self] _, done in
            defer { done() }
            guard let self else { return }
            s.state == .on ? self.offerStop(s) : self.offerStart(s)
        }
        return item
    }

    private func inviteItem(_ i: CarPlayModel.InviteRow) -> CPListItem {
        let item = CPListItem(text: i.title, detailText: i.detail, image: symbol("person.crop.circle.badge.questionmark", "#1A73E8"))
        item.handler = { [weak self] _, done in
            defer { done() }
            self?.choose(title: i.title, message: "They won't see you unless you share too.", [
                CPAlertAction(title: "Accept", style: .default) { _ in self?.run { try await $0.acceptInvite(i.owner) } },
                CPAlertAction(title: "Decline", style: .destructive) { _ in self?.run { try await $0.declineInvite(i.owner) } },
            ])
        }
        return item
    }

    private func personItem(_ p: CarPlayModel.PersonRow) -> CPListItem {
        let side = min(CPListItem.maximumImageSize.width, CPListItem.maximumImageSize.height)
        let item = CPListItem(text: p.title, detailText: p.detail,
                              image: PinImage.render(.person(p.initials), hex: p.hex, live: p.live, size: side, scale: scale))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, done in
            self?.open(p.acct)
            done()
        }
        return item
    }

    private func symbol(_ name: String, _ hex: String) -> UIImage? {
        let side = min(CPListItem.maximumImageSize.width, CPListItem.maximumImageSize.height)
        // Readable on CarPlay's light and dark lists alike: the light token by day, dark by night.
        let dark = ["#1A73E8": "#8AB4F8", "#C5221F": "#F28B82", "#5F6368": "#9AA0A6"][hex] ?? hex
        let color = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: hex) }
        let asset = UIImageAsset()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.displayScale = scale }
            let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.72, weight: .semibold))?
                .withTintColor(color.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
            guard let image else { return nil }
            let format = UIGraphicsImageRendererFormat(for: traits)
            let drawn = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                image.draw(at: CGPoint(x: (side - image.size.width) / 2, y: (side - image.size.height) / 2))
            }
            asset.register(drawn, with: traits)
        }
        return asset.image(with: UITraitCollection { $0.userInterfaceStyle = interface.carTraitCollection.userInterfaceStyle; $0.displayScale = scale })
    }

    // MARK: Person

    private func open(_ acct: String) {
        guard let p = model.people.first(where: { $0.acct == acct }) else { return }
        let t = CPInformationTemplate(title: p.title, layout: .leading, items: items(p), actions: actions(p))
        detail = (acct, t)
        interface.pushTemplate(t, animated: true, completion: nil)
    }

    private func items(_ p: CarPlayModel.PersonRow) -> [CPInformationItem] {
        // CarPlay draws the title small and the detail large, so the value is the detail.
        [CPInformationItem(title: "Straight-line distance", detail: p.distance ?? "Not known yet"),
         CPInformationItem(title: "Position \(p.source)", detail: p.freshness),
         CPInformationItem(title: p.seesMe ? "They can see you too" : "They can't see you", detail: "Sharing until \(p.until) at the latest")]
    }

    private func actions(_ p: CarPlayModel.PersonRow) -> [CPTextButton] {
        var out: [CPTextButton] = []
        if p.onMap { out.append(CPTextButton(title: "Directions", textStyle: .confirm) { [weak self] _ in self?.directions(p.acct) }) }
        if !p.seesMe, location.allowed {
            out.append(CPTextButton(title: "Share mine", textStyle: .normal) { [weak self] _ in
                self?.run { try await $0.startShare([p.acct], scope: .drive) }
            })
        }
        return out
    }

    private func updateDetail() {
        guard let detail else { return }
        if let p = model.people.first(where: { $0.acct == detail.acct }) {
            detail.template.items = items(p)
            detail.template.actions = actions(p)
        } else {
            detail.template.items = [CPInformationItem(title: nil, detail: "Sharing ended")]
            detail.template.actions = []
        }
    }

    /// Apple Maps takes it from here, on the CarPlay screen.
    private func directions(_ acct: String) {
        guard let p = model.people.first(where: { $0.acct == acct }) else { return }
        scene?.open(Directions.url(lat: p.lat, lng: p.lng), options: nil) { [weak self] ok in
            if !ok { self?.alert("Couldn't open Maps") }
        }
    }

    nonisolated func templateDidDisappear(_ template: CPTemplate, animated: Bool) {
        MainActor.assumeIsolated {
            if let d = detail, d.template === template, !interface.templates.contains(template) { detail = nil }
        }
    }

    // MARK: Map

    private func updateMap() {
        let selected = map.selectedIndex < map.pointsOfInterest.count ? map.pointsOfInterest[map.selectedIndex].userInfo as? String : nil
        let pins = model.pins
        let points = pins.map { p -> CPPointOfInterest in
            let place = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: p.lat, longitude: p.lng)))
            place.name = p.title
            let content = PinImage.Content.person(p.initials)
            let poi = CPPointOfInterest(
                location: place, title: p.title, subtitle: p.detail, summary: nil,
                detailTitle: p.title, detailSubtitle: p.detail, detailSummary: "Position \(p.source)",
                pinImage: PinImage.render(content, hex: p.hex, live: p.live, size: CPPointOfInterest.pinImageSize.width, scale: scale),
                selectedPinImage: PinImage.render(content, hex: p.hex, live: p.live, size: CPPointOfInterest.selectedPinImageSize.width, scale: scale)
            )
            poi.userInfo = p.acct
            poi.primaryButton = CPTextButton(title: "Directions", textStyle: .confirm) { [weak self] _ in self?.directions(p.acct) }
            return poi
        }
        map.setPointsOfInterest(points, selectedIndex: pins.firstIndex { $0.acct == selected } ?? NSNotFound)
    }

    nonisolated func pointOfInterestTemplate(_ template: CPPointOfInterestTemplate, didChangeMapRegion region: MKCoordinateRegion) {
        // Everyone sharing is already on the map, whatever region shows.
    }

    // MARK: Share

    /// One confirmation that says who will see the drive, then it's one tap.
    private func offerStart(_ s: CarPlayModel.Share) {
        let who = store.audience
        choose(title: "Share your location", message: names(who), [
            CPAlertAction(title: "This drive", style: .default) { [weak self] _ in
                self?.awaitingAnswer = true
                self?.store.requestShare()
            },
            CPAlertAction(title: "1 hour", style: .default) { [weak self] _ in
                self?.run { try await $0.startShare(who, scope: .hour) }
            },
        ])
    }

    private func offerStop(_ s: CarPlayModel.Share) {
        var actions = [CPAlertAction(title: "Stop sharing", style: .destructive) { [weak self] _ in
            self?.awaitingAnswer = true
            self?.store.requestStop()
        }]
        if s.canExtend {
            actions.insert(CPAlertAction(title: "Add 1 hour", style: .default) { [weak self] _ in self?.run { try await $0.extendShare() } }, at: 0)
        }
        choose(title: s.title, message: s.detail, actions)
    }

    private func names(_ who: [String]) -> String {
        let names = who.compactMap { store.profiles[$0].map { $0.driverFirst ?? $0.at } }
        let first = names.prefix(3).joined(separator: ", ")
        return "With " + (who.count > 3 ? "\(first) and \(who.count - 3) more" : first)
    }

    // MARK: Alerts

    private func run(_ work: @escaping (ConvoyStore) async throws -> Void) {
        Task {
            do { try await work(store) } catch { alert(store.online ? "That didn't work. Try again." : "No internet") }
        }
    }

    private func choose(title: String, message: String?, _ actions: [CPAlertAction]) {
        present(CPActionSheetTemplate(title: title, message: message, actions: actions + [CPAlertAction(title: "Cancel", style: .cancel) { _ in }]))
    }

    private func showFailure() {
        guard let n = store.notice, n.id != seenNotice else { return }
        seenNotice = n.id
        if awaitingAnswer, n.isError { alert(n.text) }
        awaitingAnswer = false
    }

    private func alert(_ text: String) {
        present(CPAlertTemplate(titleVariants: [text], actions: [
            CPAlertAction(title: "OK", style: .default) { [weak self] _ in self?.interface.dismissTemplate(animated: true, completion: nil) },
        ]))
    }

    private func present(_ t: CPTemplate) {
        guard running else { return }
        if interface.presentedTemplate != nil {
            interface.dismissTemplate(animated: false) { [weak self] _, _ in self?.interface.presentTemplate(t, animated: true, completion: nil) }
        } else {
            interface.presentTemplate(t, animated: true, completion: nil)
        }
    }
}
