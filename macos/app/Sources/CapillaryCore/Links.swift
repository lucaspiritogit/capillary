import Foundation

/// Where a link or page load in the app window should go.
public enum Destination: Equatable {
    case window, browser, nowhere

    /// Only the dashboard may load in the window, because it holds the token. A link the user clicks
    /// opens in the default browser, and anything else is stopped.
    public init(url: URL?, dashboardPort: UInt16, clicked: Bool, newWindow: Bool) {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            self = .nowhere
            return
        }
        if newWindow {
            self = .browser
        } else if scheme == "http" && url.host == "127.0.0.1" && url.port == Int(dashboardPort) {
            self = .window
        } else {
            self = clicked ? .browser : .nowhere
        }
    }
}
