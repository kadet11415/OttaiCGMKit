// OttaiSettingsView.swift
// Settings for the Ottai/Syai CGM manager: honest cloud/session status plus the
// cycle controls (sign in/out, activate & start, delete). Status rows refresh on
// a light timer because the manager pushes state changes through LoopKit rather
// than into this view directly.
import Foundation
import SwiftUI
import LoopKit
import LoopKitUI
import OttaiCGMKit

struct OttaiSettingsView: View {
    var cgmManager: OttaiCGMManager
    var didContinue: (() -> Void)?
    var deleteCGM: (() -> Void)?

    @State private var showSignIn = false
    @State private var errorText: String?
    @State private var tick = 0

    var body: some View {
        List {
            Section(header: Text("Cloud account")) {
                statusRow(title: "Region", value: OttaiRegion.current.qualifiedDisplayName)
                statusRow(title: "Sign-in", value: cgmManager.isSignedIn ? "Signed in" : "Not signed in")
                if cgmManager.isSignedIn {
                    Button("Sign out", role: .destructive) { signOut() }
                } else {
                    Button("Sign in…") { showSignIn = true }
                }
            }

            Section(header: Text("Sensor")) {
                let status = cgmManager.cgmManagerStatus
                statusRow(title: "Cloud ID", value: cgmManager.selectedSensorID ?? "None selected")
                statusRow(title: "Session", value: status.hasValidSensorSession ? "Active" : "No sensor")
                statusRow(title: "Activation", value: cgmManager.isActivationStarted ? "Started" : "Not started")
                statusRow(title: "Last data", value: status.lastCommunicationDate.map { Self.shortDate($0) } ?? "Never")
                if cgmManager.isSignedIn && cgmManager.selectedSensorID != nil {
                    Button("Activate & start sensor") { activate() }
                }
            }

            if let errorText {
                Section {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }

            Section {
                Button("Delete Ottai Sensor", role: .destructive, action: { deleteCGM?() })
            }
        }
        .navigationTitle(Text("Ottai / Syai"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { didContinue?() }
            }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            tick &+= 1
        }
        .sheet(isPresented: $showSignIn) {
            NavigationView {
                OttaiOnboardingView(
                    manager: cgmManager,
                    didComplete: { _ in showSignIn = false },
                    didCancel: { showSignIn = false }
                )
            }
        }
    }

    @ViewBuilder
    private func statusRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundColor(.secondary)
        }
    }

    private static func shortDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: date)
    }

    private func signOut() {
        cgmManager.signOut()
        errorText = nil
    }

    private func activate() {
        cgmManager.startSensor(startDate: Date())
    }
}