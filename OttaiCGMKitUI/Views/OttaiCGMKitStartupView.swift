//
//  OttaiCGMKitStartupView.swift
//  CGMBLEKitUI
//
//  Created by Pete Schwamb on 9/24/22.
//  Copyright © 2022 LoopKit Authors. All rights reserved.
//

import Foundation
import SwiftUI

struct OttaiCGMKitStartupView: View {
    var didContinue: (() -> Void)?
    var didCancel: (() -> Void)?

    @Environment(\.appName) private var appName

    var body: some View {
        VStack(alignment: .center, spacing: 20) {
            Spacer()
            Text(LocalizedString("Dexcom OttaiCGMKit", comment: "Title on WelcomeView"))
                .font(.largeTitle)
                .fontWeight(.semibold)
            VStack(alignment: .center) {
                Image(frameworkImage: "g7")
                    .resizable()
                    .aspectRatio(contentMode: ContentMode.fit)
                    .frame(height: 120)
                    .padding(.horizontal)
            }.frame(maxWidth: .infinity)
            Text(String(format: LocalizedString("%1$@ can read OttaiCGMKit CGM data, but you must still use the Dexcom OttaiCGMKit App for pairing, calibration, and other sensor management.", comment: "Descriptive text on OttaiCGMKitStartupView (1: appName)"), self.appName))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundColor(.secondary)
            Spacer()
            Button(action: { self.didContinue?() }) {
                Text(LocalizedString("Continue", comment:"Button title for starting setup"))
                    .actionButtonStyle(.primary)
            }
            Button(action: { self.didCancel?() } ) {
                Text(LocalizedString("Cancel", comment: "Button text to cancel OttaiCGMKit setup")).padding(.top, 20)
            }
        }
        .padding()
        .environment(\.horizontalSizeClass, .compact)
        .navigationBarTitle("")
        .navigationBarHidden(true)
    }
}

struct WelcomeView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            OttaiCGMKitStartupView()
        }
        .previewDevice("iPod touch (7th generation)")
    }
}
