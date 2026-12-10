import Foundation
import WebKit

/// Bloqueur de publicités et de traqueurs du navigateur intégré.
/// Les règles sont compilées par WebKit (comme les bloqueurs de Safari) : les requêtes
/// vers ces domaines ne partent jamais, donc les pages se chargent plus vite et sans pistage.
enum WebShield {
    static let identifier = "faxel-shield-v1"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "blockAds") as? Bool ?? true
    }

    /// Domaines de publicité et de mesure d'audience les plus courants.
    private static let blocked = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "google-analytics.com", "googletagmanager.com", "googletagservices.com",
        "adservice.google.com", "adnxs.com", "adsrvr.org", "rubiconproject.com",
        "pubmatic.com", "openx.net", "criteo.com", "criteo.net", "taboola.com",
        "outbrain.com", "zedo.com", "adcolony.com", "applovin.com", "unityads.unity3d.com",
        "scorecardresearch.com", "quantserve.com", "chartbeat.com", "hotjar.com",
        "mixpanel.com", "segment.io", "amplitude.com", "branch.io", "appsflyer.com",
        "adjust.com", "kochava.com", "inmobi.com", "smartadserver.com", "teads.tv",
        "yieldmo.com", "sharethrough.com", "moatads.com", "serving-sys.com",
        "advertising.com", "amazon-adsystem.com", "casalemedia.com", "bidswitch.net",
        "sportradarserving.com", "revcontent.com", "mgid.com", "propellerads.com",
        "popads.net", "exoclick.com", "juicyads.com", "trafficjunky.com",
    ]

    /// Éléments de page habituellement publicitaires (bannières, encarts).
    private static let hidden = [
        "[id^='google_ads']", "[id^='div-gpt-ad']", "ins.adsbygoogle",
        ".ad-banner", ".ad-container", ".advertisement", "[class*='sponsored-ad']",
    ]

    private static var json: String {
        var rules: [[String: Any]] = blocked.map { domain in
            [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?" + domain.replacingOccurrences(of: ".", with: "\\."),
                            "load-type": ["third-party"]],
                "action": ["type": "block"],
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": hidden.joined(separator: ", ")],
        ])
        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    /// Prépare les règles une fois, puis les applique à une page.
    /// En cas de souci de compilation, on continue sans bloqueur plutôt que d'échouer.
    static func apply(to configuration: WKWebViewConfiguration, completion: (() -> Void)? = nil) {
        configuration.userContentController.removeAllContentRuleLists()
        guard enabled else {
            completion?()
            return
        }
        let store = WKContentRuleListStore.default()
        store?.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
            if let list = list {
                configuration.userContentController.add(list)
                completion?()
                return
            }
            store?.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { made, _ in
                if let made = made { configuration.userContentController.add(made) }
                completion?()
            }
        }
    }

    /// Efface tout ce que les sites ont laissé sur l'iPhone (cookies, caches, stockage).
    static func clearSiteData(completion: @escaping () -> Void) {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            DispatchQueue.main.async { completion() }
        }
    }
}
