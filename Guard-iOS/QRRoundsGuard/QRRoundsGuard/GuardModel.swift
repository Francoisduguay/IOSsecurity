import Combine
import SwiftUI
import AVFoundation
import os
import QRRoundsCore

/// The app's state, for the screens.
///
/// Every security decision is made by `GuardController` (Core, unit-tested), run by `GuardEngine`.
/// This class connects it to the Keychain (`KeychainGuardStore`, `GuardKeys`), the camera, the GPS
/// (`LocationReader`) and SwiftUI, and asks for each permission when it is first needed (slide 15):
/// the camera at the first scan, the position at the first scan after the consent screen.
@MainActor
final class GuardModel: ObservableObject {
    enum Phase: Equatable {
        case starting
        case running
        /// The app can't run as it is. `canUnpair`: unpairing (a new key, pair again) would fix it.
        case problem(String, canUnpair: Bool)
    }

    enum ScanPurpose {
        case pairing
        case checkpoint
    }

    enum Sheet: Identifiable {
        case scanner(ScanPurpose)
        case consent
        case settings

        var id: String {
            switch self {
            case .scanner(.pairing):
                return "scan-pairing"
            case .scanner(.checkpoint):
                return "scan-checkpoint"
            case .consent:
                return "consent"
            case .settings:
                return "settings"
            }
        }
    }

    @Published private(set) var phase = Phase.starting
    /// The controller's state. Nil until the app has started.
    @Published private(set) var snapshot: GuardEngine.Snapshot?
    @Published var sheet: Sheet?
    /// A message for the current screen: camera off, a pairing code refused...
    @Published var notice: String?
    @Published private(set) var consentGiven = false
    /// The fingerprint of this iPhone's key: the station shows the same one in Guards.
    @Published private(set) var guardKeyFingerprint = ""
    /// The name the guard types before scanning the pairing code.
    @Published var pairingName = ""

    let location = LocationReader()
    let isSimulatorKey = GuardKeys.isSimulatorKey

    private let store = KeychainGuardStore()
    private var engine: GuardEngine?
    /// Changes with every engine: what an older one still sends (after unpairing) is ignored.
    private var engineGeneration = 0
    private var started = false
    /// The consent screen was already shown at a scan since launch ("Pas maintenant" was chosen).
    private var consentAskedThisLaunch = false
    /// The consent screen is open for the scan on its way (a checkpoint with a zone).
    private var consentForPendingScan = false
    private let logger = Logger(subsystem: "QRRoundsGuard", category: "app")

    static let cameraOff = "Camera access is off for QR Rounds. Turn it on in Settings › QR Rounds › Camera."

    // MARK: Start

    /// Reads the saved state and the key, then starts the engine. Anything wrong stops here, with the
    /// reason (fail secure): the app never makes a new key while a pairing is saved.
    func start() {
        guard !started else {
            return
        }
        started = true
        do {
            let saved = try store.load()
            let signer: any ScanSigner
            if let existing = try GuardKeys.load() {
                signer = existing
            } else if saved.pairing != nil {
                // Paired, but the key is gone: the station knows a key this phone no longer has.
                throw GuardKeysError.unusableKey
            } else {
                signer = try GuardKeys.create()
            }
            consentGiven = store.consentGiven()
            guardKeyFingerprint = KeyFingerprint.text(for: signer.publicKey)
            let controller = GuardController(signer: signer, store: store, pairing: saved.pairing,
                                             counter: saved.counter)
            run(controller)
            phase = .running
        } catch {
            logger.error("Startup refused: \(String(describing: error), privacy: .private)")
            phase = .problem(Self.sentence(for: error), canUnpair: Self.unpairingFixes(error))
            started = false
        }
    }

    private func run(_ controller: GuardController) {
        engineGeneration += 1
        let generation = engineGeneration
        let engine = GuardEngine(controller: controller)
        engine.onSnapshot = { [weak self] snapshot in
            guard let self, self.engineGeneration == generation else {
                return
            }
            if snapshot.number > (self.snapshot?.number ?? 0) {
                self.snapshot = snapshot
            }
        }
        engine.onReadPosition = { [weak self] needsPosition in
            guard let self, self.engineGeneration == generation else {
                return
            }
            self.readPosition(needsPosition: needsPosition)
        }
        self.engine = engine
        engine.start()
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .active:
            engine?.resume()
        case .background:
            engine?.pause()
        default:
            break
        }
    }

    // MARK: Pairing

    func scanPairingCodeTapped() {
        notice = nil
        let name = pairingName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try GuardRecord.validateName(name)
        } catch {
            notice = Self.sentence(for: error)
            return
        }
        openScanner(for: .pairing)
    }

    func checkPairing() {
        engine?.checkPairing()
    }

    func cancelPairing() {
        engine?.cancelPairing()
    }

    private func startPairing(code: String) {
        let name = pairingName.trimmingCharacters(in: .whitespacesAndNewlines)
        engine?.startPairing(code: code, guardName: name) { [weak self] error in
            self?.notice = Self.sentence(for: error)
        }
    }

    // MARK: Connection

    func connect() {
        notice = nil
        engine?.connect()
    }

    // MARK: Scans

    /// "Scan checkpoint". The first time, the consent screen comes first (docs/privacy-gdpr.md, section
    /// 7): the position is never asked for before the guard has read it.
    func scanCheckpointTapped() {
        notice = nil
        if !consentGiven, !consentAskedThisLaunch {
            consentAskedThisLaunch = true
            consentForPendingScan = false
            sheet = .consent
            return
        }
        openScanner(for: .checkpoint)
    }

    /// The camera (or the Simulator's paste field) read a code.
    func codeScanned(_ text: String, purpose: ScanPurpose) {
        sheet = nil
        switch purpose {
        case .pairing:
            startPairing(code: text)
        case .checkpoint:
            engine?.scan(code: text)
        }
    }

    /// The controller checked the code and wants one position for the scan.
    private func readPosition(needsPosition: Bool) {
        guard consentGiven else {
            if needsPosition {
                // "Pas maintenant" was chosen, and this checkpoint has a zone: the consent screen
                // comes back (docs/privacy-gdpr.md, section 7). Without a position, nothing is sent.
                consentForPendingScan = true
                sheet = .consent
            } else {
                engine?.positionRead(nil)
            }
            return
        }
        readPositionOnce()
    }

    private func readPositionOnce() {
        location.readOnce { [weak self] fix in
            self?.engine?.positionRead(fix)
        }
    }

    // MARK: Consent

    func consentAccepted() {
        do {
            try store.saveConsent()
        } catch {
            notice = Self.sentence(for: error)
        }
        consentGiven = true
        // iOS asks now, over the consent screen; then the scan goes on.
        location.requestPermission { [weak self] in
            guard let self else {
                return
            }
            if self.consentForPendingScan {
                self.consentForPendingScan = false
                self.sheet = nil
                self.readPositionOnce()
            } else {
                self.openScanner(for: .checkpoint)
            }
        }
    }

    /// "Pas maintenant": no position. At a checkpoint with a zone, the controller then sends nothing.
    func consentDeclined() {
        if consentForPendingScan {
            consentForPendingScan = false
            sheet = nil
            engine?.positionRead(nil)
        } else {
            openScanner(for: .checkpoint)
        }
    }

    /// Settings › Privacy: the app stops reading the position (iOS's own setting is separate).
    func withdrawConsent() {
        do {
            try store.withdrawConsent()
            consentGiven = false
        } catch {
            notice = Self.sentence(for: error)
        }
    }

    // MARK: Camera

    private func openScanner(for purpose: ScanPurpose) {
        #if DEBUG && targetEnvironment(simulator)
        // No camera in the Simulator: the sheet shows a field to paste the code's text.
        sheet = .scanner(purpose)
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sheet = .scanner(purpose)
        case .notDetermined:
            sheet = nil
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor [weak self] in
                    if granted {
                        self?.sheet = .scanner(purpose)
                    } else {
                        self?.notice = Self.cameraOff
                    }
                }
            }
        default:
            sheet = nil
            notice = Self.cameraOff
        }
        #endif
    }

    // MARK: Unpairing

    /// Deletes this iPhone's key, pairing, counter and consent, then starts again with a new key, not
    /// paired. The supervisor should also revoke the phone on the station.
    func unpair() {
        engineGeneration += 1
        sheet = nil
        notice = nil
        snapshot = nil
        phase = .starting
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self else {
                return
            }
            do {
                try self.store.deleteAll()
                try GuardKeys.delete()
            } catch {
                self.phase = .problem(Self.sentence(for: error), canUnpair: true)
                return
            }
            self.consentGiven = false
            self.consentAskedThisLaunch = false
            self.pairingName = ""
            self.started = false
            self.start()
        }
        if let engine {
            self.engine = nil
            engine.stop(then: finish)
        } else {
            finish()
        }
    }

    // MARK: Sentences

    static func sentence(for error: Error) -> String {
        switch error {
        case let error as GuardKeysError:
            return error.description
        case let error as SavedStateError:
            return error.description
        case let error as KeychainError:
            return error.description
        case let error as PairingCodeError:
            return error.description
        case let error as PairedGuardsError:
            return error.description
        case let error as GuardControllerError:
            return error.description
        default:
            return "Something went wrong. Try again."
        }
    }

    private static func unpairingFixes(_ error: Error) -> Bool {
        if error is SavedStateError {
            return true
        }
        if let keysError = error as? GuardKeysError, case .unusableKey = keysError {
            return true
        }
        return false
    }
}
