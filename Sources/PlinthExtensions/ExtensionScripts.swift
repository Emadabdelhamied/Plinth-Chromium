import Foundation

/// The scripts Plinth runs to ask Chromium about extensions. They run in two kinds of hidden page:
/// Chromium's own chrome://extensions (the list, turning on and off) and a page of the extension itself
/// (its toolbar button's state), because only an extension may read its own `chrome.action`.
/// Everything put into a script is JSON-encoded, so no value can add code.
public enum ExtensionScripts {
    /// True once chrome://extensions can be asked things.
    public static let managerReady = "typeof chrome !== 'undefined' && !!chrome.developerPrivate && !!chrome.management"

    /// True once an extension's page has its APIs. The manifest is the page: it runs none of the
    /// extension's own code.
    public static let extensionPageReady = "typeof chrome !== 'undefined' && !!chrome.runtime && !!chrome.runtime.id && !!chrome.tabs"

    public static func probeURL(_ id: String) -> String { "chrome-extension://\(id)/manifest.json" }

    public static let list = """
    chrome.developerPrivate.getExtensionsInfo({includeDisabled: true, includeTerminated: true}).then(all => all.map(e => ({
      id: e.id, name: e.name, version: e.version, type: e.type, state: e.state, location: e.location, path: e.path,
      description: e.description, userMayModify: e.userMayModify, mustRemainInstalled: e.mustRemainInstalled,
      optionsPage: e.optionsPage, permissions: e.permissions, webStoreUrl: e.webStoreUrl
    })))
    """

    /// Turns an extension on or off. Resolves to its state afterwards ("ENABLED", "DISABLED").
    public static func setEnabled(_ id: String, _ on: Bool) -> String {
        """
        chrome.management.setEnabled(\(literal(id)), \(on))
          .then(() => chrome.developerPrivate.getExtensionInfo(\(literal(id)))).then(e => e.state)
        """
    }

    /// The tab id of the page Chromium counts as in front.
    public static let activeTab =
        "chrome.tabs.query({active: true, lastFocusedWindow: true}).then(t => t.length ? {id: t[0].id, url: t[0].url || ''} : null)"

    /// The toolbar button on each of `tabs`, run in a page of the extension. A tab that has gone is
    /// left out of the answer.
    public static func actionStates(tabs: [Int]) -> String {
        """
        (async () => {
          const action = chrome.action || chrome.browserAction;
          if (!action) return {};
          const out = {};
          for (const tab of \(literal(tabs.isEmpty ? [ActionState.noTab] : tabs))) {
            const details = tab < 0 ? {} : {tabId: tab};
            const ask = async (call, otherwise) => { try { return await call(); } catch (e) { return otherwise; } };
            try {
              if (tab >= 0) await chrome.tabs.get(tab);
            } catch (e) { continue; }
            out[tab] = {
              text: await ask(() => action.getBadgeText(details), ""),
              color: await ask(() => action.getBadgeBackgroundColor(details), null),
              textColor: await ask(() => action.getBadgeTextColor(details), null),
              title: await ask(() => action.getTitle(details), ""),
              popup: await ask(() => action.getPopup(details), ""),
              enabled: await ask(() => tab < 0 ? true : action.isEnabled(tab), true)
            };
          }
          return out;
        })()
        """
    }

    /// Run in the extension's service worker: fires `action.onClicked` for a tab, as a toolbar click does.
    public static func click(tab: Int) -> String {
        """
        (async () => {
          const action = chrome.action || chrome.browserAction;
          if (!action || !action.onClicked || typeof action.onClicked.dispatch !== "function") return "unsupported";
          if (!action.onClicked.hasListeners()) return "no listener";
          action.onClicked.dispatch(await chrome.tabs.get(\(literal(tab))));
          return "clicked";
        })()
        """
    }

    /// Run in a page of the extension: removes it. Plinth has already asked.
    public static let uninstallSelf = "chrome.management.uninstallSelf({showConfirmDialog: false}).then(() => true)"

    /// `value` as a JavaScript literal.
    static func literal(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else {
            return "null"
        }
        // These two end a line in JavaScript but not in JSON.
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
