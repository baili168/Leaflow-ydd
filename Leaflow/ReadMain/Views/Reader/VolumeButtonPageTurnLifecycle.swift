import AVFoundation
import SwiftUI
import UIKit

struct VolumeButtonPageTurnEligibilityState: Equatable {
    let isEnabled: Bool
    let pageCount: Int
    let isInteractionBlocked: Bool
    let isSpeaking: Bool
    let isPaused: Bool

    var allowsMonitoringInReader: Bool {
        isEnabled
            && pageCount > 0
            && !isInteractionBlocked
            && !isSpeaking
            && !isPaused
    }
}

@MainActor
enum VolumeButtonPageTurnRuntimeState {
    static var allowsMonitoring: Bool {
        UIApplication.shared.applicationState == .active && !isAudioPlaybackActive
    }

    private static var isAudioPlaybackActive: Bool {
        let session = AVAudioSession.sharedInstance()
        return session.isOtherAudioPlaying
            || session.secondaryAudioShouldBeSilencedHint
            || (AudioBookService.shared.isPlaying && !AudioBookService.shared.isPaused)
    }
}

private struct VolumeButtonPageTurnLifecycleModifier: ViewModifier {
    let eligibilityState: VolumeButtonPageTurnEligibilityState
    let monitor: VolumeButtonPageTurnMonitor
    let onTurn: (ReaderPageTurnDirection) -> Void

    func body(content: Content) -> some View {
        content
            .lfOnChange(of: eligibilityState) { _, _ in
                syncMonitor()
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.silenceSecondaryAudioHintNotification)) { _ in
                syncMonitor()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                monitor.stop(restoreVolume: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                syncMonitor()
            }
            .onAppear {
                syncMonitor()
            }
            .onDisappear {
                monitor.stop(restoreVolume: true)
            }
    }

    private func syncMonitor() {
        guard eligibilityState.allowsMonitoringInReader,
              VolumeButtonPageTurnRuntimeState.allowsMonitoring else {
            monitor.stop(restoreVolume: true)
            return
        }

        monitor.start(onTurn: onTurn)
    }
}

extension View {
    func volumeButtonPageTurnLifecycle(
        eligibilityState: VolumeButtonPageTurnEligibilityState,
        monitor: VolumeButtonPageTurnMonitor,
        onTurn: @escaping (ReaderPageTurnDirection) -> Void
    ) -> some View {
        modifier(VolumeButtonPageTurnLifecycleModifier(
            eligibilityState: eligibilityState,
            monitor: monitor,
            onTurn: onTurn
        ))
    }
}
