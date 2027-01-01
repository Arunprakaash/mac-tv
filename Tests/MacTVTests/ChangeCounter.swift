import Observation

/// Counts how often what `read` reads changes: each one redraws a view whose body reads the same.
@MainActor
final class ChangeCounter {
    private(set) var changes = 0
    private let read: () -> Void

    init(_ read: @escaping () -> Void) {
        self.read = read
        watch()
    }

    private func watch() {
        withObservationTracking(read) { [weak self] in
            MainActor.assumeIsolated {
                self?.changes += 1
                self?.watch()
            }
        }
    }
}
