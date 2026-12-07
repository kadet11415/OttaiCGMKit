//
//  CGMBLEKitOttaiCGMKitPlugin.swift
//  CGMBLEKitOttaiCGMKitPlugin
//
//  Created by Pete Schwamb on 9/24/22.
//  Copyright © 2022 LoopKit Authors. All rights reserved.
//

import os.log
import LoopKitUI
import OttaiCGMKit
import OttaiCGMKitUI

class OttaiCGMKitPlugin: NSObject, CGMManagerUIPlugin {
    private let log = OSLog(category: "OttaiCGMKitPlugin")

    public var cgmManagerType: CGMManagerUI.Type? {
        return OttaiCGMManager.self
    }

    override init() {
        super.init()
        log.default("Instantiated")
    }
}
