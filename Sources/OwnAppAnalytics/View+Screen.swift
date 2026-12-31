import SwiftUI

extension View {
    /// Counts a view of this screen each time it is shown, and the time spent on it.
    ///
    /// Put it on whole screens, sheets included, not on a container and on the screen inside it.
    public func ownAnalyticsScreen(name: AnalyticsText) -> some View { modifier(ScreenTracker(name: name)) }
}

private struct ScreenTracker: ViewModifier {
    let name: AnalyticsText
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { Engine.shared.screenAppeared(token, name) }
            .onDisappear { Engine.shared.screenDisappeared(token) }
    }
}
