// OttaiOnboardingView.swift
// The full-cycle Ottai/Syai onboarding: region → cloud sign-in (email+password
// for Global/Syai, phone+SMS for China) → account sensor list (or manual Cloud ID)
// → activation (start sensor). Every step drives the real vendored cloud engine
// through the public OttaiCGMManager control API — nothing is hardcoded.
import Foundation
import SwiftUI
import OttaiCGMKit

struct OttaiOnboardingView: View {
    var didComplete: ((OttaiCGMManager) -> Void)?
    var didCancel: (() -> Void)?

    private let manager: OttaiCGMManager

    @State private var step: Step = .intro
    @State private var family: OttaiFamily = .syai
    @State private var region: OttaiRegion = .syaiGlobal
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var phone: String = ""
    @State private var smsCode: String = ""
    @State private var smsRequestId: String = ""
    @State private var sensors: [OttaiCloudSensor] = []
    @State private var manualCloudID: String = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var noticeText: String?
    @State private var startDate = Date()
    @State private var showQRScanner = false

    enum Step { case intro, family, region, signIn, smsVerify, sensors, activate }

    init(manager: OttaiCGMManager? = nil,
         didComplete: ((OttaiCGMManager) -> Void)? = nil,
         didCancel: (() -> Void)? = nil) {
        self.manager = manager ?? OttaiCGMManager()
        self.didComplete = didComplete
        self.didCancel = didCancel
    }

    var body: some View {
        content
            .onAppear(perform: start)
            .sheet(isPresented: $showQRScanner) {
                OttaiQRScannerView(onScan: handleQRScan, onCancel: { showQRScanner = false })
            }
    }

    // MARK: - Steps

    @ViewBuilder
    private var content: some View {
        switch step {
        case .intro: introStep
        case .family: familyStep
        case .region: regionStep
        case .signIn: emailSignInStep
        case .smsVerify: smsSignInStep
        case .sensors: sensorStep
        case .activate: activateStep
        }
    }

    private var introStep: some View {
        Form {
            Section {
                Text("Ottai / Syai CGM")
                    .font(.largeTitle.bold())
                Text("Sign in to your Ottai or Syai cloud account to load your sensor, then activate it. Loop will receive live readings and cloud history from the sensor.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Section {
                Button("Continue") { step = .family }
                    .buttonStyle(.borderedProminent)
                Button("Cancel") { didCancel?() }
            }
        }
    }

    /// WS-7 two-step picker: family first (Ottai / Syai), then the server
    /// region inside that family.
    private var familyStep: some View {
        Form {
            Section(header: Text("Cloud family")) {
                Picker("Family", selection: $family) {
                    ForEach(OttaiFamily.allCases, id: \.self) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                Text(family == .ottai
                     ? "Ottai accounts: China (phone + SMS) or Global (email + password)."
                     : "Syai accounts: Global, Russia or China (email + password).")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Section {
                Button("Continue") {
                    // Keep the current region when it belongs to the chosen family;
                    // otherwise jump to that family's first region.
                    if region.family != family { region = OttaiRegion.regions(in: family).first ?? region }
                    step = .region
                }
                .buttonStyle(.borderedProminent)
                Button("Back") { step = .intro }
            }
        }
    }

    private var regionStep: some View {
        Form {
            Section(header: Text("\(family.displayName) server region")) {
                Picker("Region", selection: $region) {
                    ForEach(OttaiRegion.regions(in: family)) { r in
                        Text(r.displayName).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                Text(regionHint)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Section {
                Button("Continue") {
                    manager.setRegion(region)
                    step = region.usesSms ? .smsVerify : .signIn
                }
                .buttonStyle(.borderedProminent)
                Button("Back") { step = .family }
            }
        }
    }

    private var regionHint: String {
        region.usesSms
            ? "China accounts sign in with the phone number and an SMS code."
            : "\(region.qualifiedDisplayName) accounts sign in with email and password."
    }

    private var emailSignInStep: some View {
        Form {
            Section(header: Text("Sign in to \(region.qualifiedDisplayName)")) {
                TextField("Email", text: $email)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                SecureField("Password", text: $password)
            }
            errorSection
            Section {
                Button("Sign in") { signInEmail() }
                    .disabled(busy || email.isEmpty || password.isEmpty)
                    .buttonStyle(.borderedProminent)
                Button("Back") { step = .region }
            }
        }
    }

    private var smsSignInStep: some View {
        Form {
            if smsRequestId.isEmpty {
                Section(header: Text("China phone sign-in")) {
                    TextField("Phone number", text: $phone)
                        .keyboardType(.phonePad)
                        .textInputAutocapitalization(.never)
                }
                errorSection
                Section {
                    Button("Send code") { requestCode() }
                        .disabled(busy || phone.isEmpty)
                        .buttonStyle(.borderedProminent)
                    Button("Back") { step = .region }
                }
            } else {
                Section(header: Text("Code sent to \(phone)")) {
                    TextField("SMS code", text: $smsCode)
                        .keyboardType(.numberPad)
                }
                errorSection
                Section {
                    Button("Sign in") { verifySMS() }
                        .disabled(busy || smsCode.isEmpty)
                        .buttonStyle(.borderedProminent)
                    Button("Back") {
                        smsRequestId = ""
                        smsCode = ""
                        step = .smsVerify
                    }
                }
            }
        }
    }

    private var sensorStep: some View {
        Form {
            Section(header: Text("Sensors in account")) {
                if busy {
                    HStack { ProgressView(); Text("Loading…").foregroundColor(.secondary) }
                } else if sensors.isEmpty {
                    Text("No sensors found in the cloud account. Scan the sensor QR code, enter the Cloud ID manually below, or go back to switch region/account.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(sensors) { sensor in
                        Button {
                            chooseSensor(sensor)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sensor.mac)
                                Text(sensor.detail)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    Button("Reload") { loadSensors() }
                        .disabled(busy)
                }
            }
            Section(header: Text("Manual Cloud ID")) {
                TextField("Sensor Cloud ID (MAC)", text: $manualCloudID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Use Cloud ID") { useManualCloudID() }
                    .disabled(busy || manualCloudID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section(header: Text("Scan QR code")) {
                Button("Scan sensor QR code") { showQRScanner = true }
                    .disabled(busy)
            }
            Section {
                Button("Sign out", role: .destructive) { signOutOfAccount() }
                Button("Back") { step = .region }
                Button("Cancel", role: .cancel) { didCancel?() }
            }
            errorSection
        }
    }

    private var activateStep: some View {
        Form {
            Section {
                Text("Activate sensor \(manager.selectedSensorID ?? "")")
                    .font(.headline)
                Text("Activation starts the sensor and cannot be undone. Live readings and cloud history will flow to Loop once the sensor is in range.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                DatePicker("Start date", selection: $startDate, displayedComponents: [.date, .hourAndMinute])
            }
            errorSection
            Section {
                Button("Activate & start") { activate() }
                    .buttonStyle(.borderedProminent)
                Button("Back") { step = .sensors }
            }
        }
    }

    @ViewBuilder
    private var errorSection: some View {
        if let errorText {
            Section {
                Text(errorText)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        }
    }

    // MARK: - Actions

    private func start() {
        region = OttaiRegion.current
        family = region.family
        let saved = OttaiCGMManager.savedAccountLogin
        if region.usesSms {
            phone = saved
        } else {
            email = saved
        }
        if OttaiCGMManager.isSignedIn {
            loadSensors()
        }
    }

    private func signInEmail() {
        busy = true
        errorText = nil
        manager.signIn(email: email, password: password, region: region) { result in
            busy = false
            switch result {
            case .success:
                loadSensors()
            case .failure(let error):
                errorText = error.localizedDescription
            }
        }
    }

    private func requestCode() {
        busy = true
        errorText = nil
        manager.requestSmsCode(phone: phone) { result in
            busy = false
            switch result {
            case .success(let requestId):
                smsRequestId = requestId
                noticeText = "Code sent."
            case .failure(let error):
                errorText = error.localizedDescription
            }
        }
    }

    private func verifySMS() {
        busy = true
        errorText = nil
        manager.signIn(phone: phone, code: smsCode, requestId: smsRequestId) { result in
            busy = false
            switch result {
            case .success:
                smsRequestId = ""
                smsCode = ""
                loadSensors()
            case .failure(let error):
                errorText = error.localizedDescription
            }
        }
    }

    private func loadSensors() {
        busy = true
        errorText = nil
        step = .sensors
        manager.loadAccountSensors { result in
            busy = false
            switch result {
            case .success(let list):
                sensors = list
            case .failure(let error):
                sensors = []
                errorText = error.localizedDescription
            }
        }
    }

    private func chooseSensor(_ sensor: OttaiCloudSensor) {
        errorText = nil
        do {
            try manager.selectSensor(cloudID: sensor.mac)
            step = .activate
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func useManualCloudID() {
        errorText = nil
        do {
            try manager.selectSensor(cloudID: manualCloudID)
            manualCloudID = ""
            step = .activate
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// Drop the cloud session and return to the region/sign-in flow.
    private func signOutOfAccount() {
        manager.signOut()
        sensors = []
        smsRequestId = ""
        smsCode = ""
        errorText = nil
        noticeText = nil
        step = .region
    }

    /// QR scan result: extract the MAC and jump straight to activation.
    private func handleQRScan(_ payload: String) {
        showQRScanner = false
        errorText = nil
        guard let mac = OttaiQRMAC.extract(from: payload) else {
            errorText = "QR code does not contain a sensor MAC."
            return
        }
        manualCloudID = mac
        do {
            try manager.selectSensor(cloudID: mac)
            step = .activate
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func activate() {
        manager.startSensor(startDate: startDate)
        didComplete?(manager)
    }
}