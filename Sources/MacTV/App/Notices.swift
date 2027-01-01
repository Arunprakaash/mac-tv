import SwiftUI

/// The passing messages shown over everything: a toast, the volume indicator and a controller
/// connecting or disconnecting. They're kept apart from `TVController`, so one appearing redraws
/// only the views that show it.
@MainActor
@Observable
final class Notices {
    private(set) var toast: String?
    /// Shown for a moment after the remote changes the volume.
    private(set) var volume: VolumeLevel?
    private(set) var controller: ControllerNotice?

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var controllerTask: Task<Void, Never>?

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func showVolume(_ level: VolumeLevel) {
        withAnimation(Motion.appear) { volume = level }
        volumeTask?.cancel()
        volumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation(Motion.appear) { self?.volume = nil } }
        }
    }

    func showController(_ notice: ControllerNotice) {
        withAnimation(Motion.appear) { controller = notice }
        controllerTask?.cancel()
        controllerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation(Motion.appear) { self?.controller = nil } }
        }
    }
}

/// The notices' layer over every screen. It never takes the pointer. Always in place, and one group, so
/// each notice's glass materializes in and out and the system draws them together.
struct NoticesOverlay: View {
    let notices: Notices

    var body: some View {
        TVCanvas {
            GlassGroup {
                ZStack {
                    // They share the corner, one under the other when both are up.
                    VStack(alignment: .trailing, spacing: 16) {
                        if let notice = notices.controller {
                            ControllerBanner(notice: notice).tvGlassTransition()
                        }
                        if let volume = notices.volume {
                            VolumeHUD(volume: volume).tvGlassTransition()
                        }
                    }
                    .placed(.topTrailing)
                    if let toast = notices.toast {
                        Text(toast)
                            .font(.tv(.callout))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 34).padding(.vertical, 18)
                            .tvGlass(in: Capsule())
                            .tvGlassTransition()
                            .placed(.top)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(Motion.appear, value: notices.toast)
    }
}

private extension View {
    /// Level with the status row, which makes way for the notices in its corner.
    func placed(_ alignment: Alignment) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .padding(.horizontal, Inset.screen)
            .padding(.top, Inset.statusRow)
    }
}
