import CarPlay

/// CarPlay's entry point. The system creates it when a car connects (by cable or wirelessly),
/// with or without the iPhone app on screen.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var coordinator: CarPlayCoordinator?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        let services = AppServices.shared
        services.store.start()
        coordinator = CarPlayCoordinator(store: services.store, location: services.location, interface: interfaceController, scene: scene)
        coordinator?.start()
        services.location.screen("carplay", visible: true)
        services.store.findPeople()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        coordinator?.stop()
        coordinator = nil
        // Sharing is not tied to the cable: a running share ends by time, by Stop, or on the server.
        AppServices.shared.location.screen("carplay", visible: false)
    }

    func sceneWillEnterForeground(_ scene: UIScene) { AppServices.shared.store.refresh() }
}
