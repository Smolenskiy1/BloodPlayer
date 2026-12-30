import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

/// Bridges playback metadata and lock-screen / Control Center commands to MPRemoteCommandCenter.
@MainActor
final class NowPlayingBridge {
    private var isConfigured = false
    private var commandTargets: [Any] = []

    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?

    func configure() {
        guard !isConfigured else { return }
        isConfigured = true

        // NOTE: Do NOT call deprecated UIApplication.beginReceivingRemoteControlEvents()
        // alongside MPRemoteCommandCenter — Apple warns mixing them causes hardware
        // events (such as AirPods Automatic Ear Detection pause) to route to the legacy
        // UIResponder chain and be dropped in SwiftUI apps.
        let center = MPRemoteCommandCenter.shared()

        // Disable unused commands so iOS displays clean Prev / Play-Pause / Next + scrubber
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.changeRepeatModeCommand.isEnabled = false
        center.changeShuffleModeCommand.isEnabled = false
        center.likeCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false
        center.ratingCommand.isEnabled = false

        center.playCommand.isEnabled = true
        commandTargets.append(center.playCommand.addTarget { [weak self] _ in
            Self.runOnMain { self?.onPlay?() }
            return .success
        })

        center.pauseCommand.isEnabled = true
        commandTargets.append(center.pauseCommand.addTarget { [weak self] _ in
            Self.runOnMain { self?.onPause?() }
            return .success
        })

        center.stopCommand.isEnabled = true
        commandTargets.append(center.stopCommand.addTarget { [weak self] _ in
            Self.runOnMain { self?.onPause?() }
            return .success
        })

        center.togglePlayPauseCommand.isEnabled = true
        commandTargets.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Self.runOnMain { self?.onTogglePlayPause?() }
            return .success
        })

        center.nextTrackCommand.isEnabled = true
        commandTargets.append(center.nextTrackCommand.addTarget { [weak self] _ in
            Self.runOnMain { self?.onNext?() }
            return .success
        })

        center.previousTrackCommand.isEnabled = true
        commandTargets.append(center.previousTrackCommand.addTarget { [weak self] _ in
            Self.runOnMain { self?.onPrevious?() }
            return .success
        })

        center.changePlaybackPositionCommand.isEnabled = true
        commandTargets.append(center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            Self.runOnMain { self?.onSeek?(target) }
            return .success
        })
    }

    private nonisolated static func runOnMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                action()
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    action()
                }
            }
        }
    }

    func update(
        song: Song?,
        isPlaying: Bool,
        elapsedTime: TimeInterval,
        duration: TimeInterval,
        artworkImage: PlatformImage? = nil
    ) {
        let center = MPNowPlayingInfoCenter.default()
        guard let song else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsedTime),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        // Only set duration when positive so the Lock Screen scrubber appears reliably once known
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }

        #if canImport(UIKit)
        if let img = artworkImage, img.size.width > 0, img.size.height > 0 {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        #endif

        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}

#if canImport(UIKit)
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif
