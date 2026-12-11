import Foundation

/// Gets the fault-code titles ready off the main thread.
///
/// The first title lookup used to parse the whole title file where it was asked for — in a view's body,
/// on the main thread, in the middle of showing a list of codes. Now the parse is started in the
/// background when the app starts, and a view that needs a title before it is done shows the row without
/// one and fills it in when `ready` turns true.
@MainActor
final class DTCTitleStore: ObservableObject {
    static let shared = DTCTitleStore()

    @Published private(set) var ready: Bool
    private var started = false

    private init() {
        ready = DataPackage.bundled.dtcTitlesReady(turkish: AppLanguage.isTurkish)
    }

    /// Starts the parse once. Safe to call from every view that shows a code.
    func warm() {
        guard !ready, !started else { return }
        started = true
        let turkish = AppLanguage.isTurkish
        Task.detached(priority: .utility) {
            DataPackage.bundled.prepareDTCTitles(turkish: turkish)
            await MainActor.run { DTCTitleStore.shared.ready = true }
        }
    }
}
