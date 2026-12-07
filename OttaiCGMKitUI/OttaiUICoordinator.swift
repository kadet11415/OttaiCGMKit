// OttaiUICoordinator.swift
// Onboarding + settings coordinator for the Ottai/Syai CGM manager.
import Foundation
import LoopKitUI
import OttaiCGMKit

class OttaiUICoordinator: UINavigationController, CGMManagerOnboarding, CompletionNotifying, UINavigationControllerDelegate {
    var cgmManagerOnboardingDelegate: CGMManagerOnboardingDelegate?
    var completionDelegate: CompletionDelegate?
    var cgmManager: OttaiCGMManager?
    var displayGlucosePreference: DisplayGlucosePreference
    var colorPalette: LoopUIColorPalette

    init(cgmManager: OttaiCGMManager? = nil,
         colorPalette: LoopUIColorPalette,
         displayGlucosePreference: DisplayGlucosePreference,
         allowDebugFeatures: Bool) {
        self.cgmManager = cgmManager
        self.colorPalette = colorPalette
        self.displayGlucosePreference = displayGlucosePreference
        super.init(navigationBarClass: UINavigationBar.self, toolbarClass: UIToolbar.self)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        navigationBar.prefersLargeTitles = true
        setViewControllers([initialView()], animated: false)
    }

    private func initialView() -> UIViewController {
        if cgmManager == nil {
            // Full-cycle onboarding: region → cloud sign-in → sensor list → activate.
            let rootView = OttaiOnboardingView(
                didComplete: { [weak self] manager in self?.finishOnboarding(with: manager) },
                didCancel: { [weak self] in
                    if let self = self {
                        self.completionDelegate?.completionNotifyingDidComplete(self)
                    }
                }
            )
            let hostingController = DismissibleHostingController(content: rootView, colorPalette: colorPalette)
            hostingController.navigationItem.largeTitleDisplayMode = .never
            hostingController.title = nil
            return hostingController
        } else {
            let view = OttaiSettingsView(
                cgmManager: cgmManager!,
                didContinue: { [weak self] in
                    if let self = self {
                        self.completionDelegate?.completionNotifyingDidComplete(self)
                    }
                },
                deleteCGM: { [weak self] in
                    self?.cgmManager?.notifyDelegateOfDeletion {
                        DispatchQueue.main.async {
                            guard let self = self else { return }
                            self.completionDelegate?.completionNotifyingDidComplete(self)
                            self.dismiss(animated: true)
                        }
                    }
                }
            )
            return DismissibleHostingController(content: view, colorPalette: colorPalette)
        }
    }

    /// Onboarding finished with a manager that completed the real cycle steps
    /// (cloud sign-in + sensor selection). Hand it to LoopKit.
    private func finishOnboarding(with manager: OttaiCGMManager) {
        cgmManager = manager
        cgmManagerOnboardingDelegate?.cgmManagerOnboarding(didCreateCGMManager: manager)
        cgmManagerOnboardingDelegate?.cgmManagerOnboarding(didOnboardCGMManager: manager)
        completionDelegate?.completionNotifyingDidComplete(self)
    }
}
