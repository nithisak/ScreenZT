// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import Foundation
import NetworkExtension

struct BikeWiFi {
    static func join(ssid: String, password: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let config: NEHotspotConfiguration
        if password.isEmpty {
            config = NEHotspotConfiguration(ssid: ssid)
        } else {
            config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        }
        config.joinOnce = false
        NEHotspotConfigurationManager.shared.apply(config) { error in
            if let error = error as NSError? {
                // alreadyAssociated is success: iPhone is already on the desired Wi-Fi.
                if error.domain == NEHotspotConfigurationErrorDomain &&
                    error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
                    completion(.success(()))
                } else { completion(.failure(error)) }
            } else { completion(.success(())) }
        }
    }
}
