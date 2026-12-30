import Foundation

// MARK: - Repeat Mode

enum RepeatMode: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case all = 1
    case one = 2

    var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

// MARK: - Playback Queue (with separated manual "Up Next" queue, matching macOS queue.mine / queue.rest)

struct PlaybackQueue: Sendable {
    private(set) var sourcePlaylistURI: String?
    private(set) var originalOrder: [String] = []
    private(set) var items: [String] = []
    private(set) var currentIndex: Int = 0
    private(set) var isShuffled: Bool = false
    var repeatMode: RepeatMode = .off

    /// Manually added tracks ("Добавлено вручную", plays before `rest`).
    private(set) var manualUpNext: [String] = []
    /// Non-nil when the currently playing track was popped from `manualUpNext`.
    private(set) var playingManualTrackID: String? = nil

    var currentSongID: String? {
        if let playingManualTrackID { return playingManualTrackID }
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    /// Upcoming auto-queue track IDs strictly after the current position.
    var rest: [String] {
        guard !items.isEmpty else { return [] }
        if playingManualTrackID != nil {
            // While playing a manual track, currentIndex still points to the last main-queue track
            guard currentIndex + 1 < items.count else { return [] }
            return Array(items[(currentIndex + 1)...])
        }
        guard currentIndex + 1 < items.count else { return [] }
        return Array(items[(currentIndex + 1)...])
    }

    var previousTracks: [String] {
        guard currentIndex > 0 else { return [] }
        return Array(items[0..<currentIndex])
    }

    var isEmpty: Bool { items.isEmpty && manualUpNext.isEmpty && playingManualTrackID == nil }
    var count: Int { items.count }

    /// Replaces the queue with a new list of song IDs.
    mutating func load(
        songIDs: [String],
        startAt index: Int = 0,
        playlistURI: String?,
        shuffled: Bool = false,
        forceStrictSequential: Bool = false
    ) {
        self.sourcePlaylistURI = playlistURI
        self.originalOrder = songIDs
        self.playingManualTrackID = nil

        guard !songIDs.isEmpty else {
            self.items = []
            self.currentIndex = 0
            self.isShuffled = false
            return
        }

        let safeIndex = min(max(0, index), songIDs.count - 1)
        if shuffled && !forceStrictSequential {
            let selected = songIDs[safeIndex]
            var others = songIDs
            others.remove(at: safeIndex)
            others.shuffle()
            self.items = [selected] + others
            self.currentIndex = 0
            self.isShuffled = true
        } else {
            self.items = songIDs
            self.currentIndex = safeIndex
            self.isShuffled = false
        }
    }

    /// Appends unique track IDs to the end of the queue (used for My Wave infinite paging).
    mutating func appendUnique(_ newIDs: [String]) {
        guard !newIDs.isEmpty else { return }
        var seen = Set(items)
        for id in newIDs where !seen.contains(id) {
            seen.insert(id)
            items.append(id)
            originalOrder.append(id)
        }
    }

    /// Adds a track to the manual "Добавлено вручную" queue (plays before `rest`).
    mutating func enqueueNext(_ songID: String) {
        if items.isEmpty && playingManualTrackID == nil && manualUpNext.isEmpty {
            items = [songID]
            originalOrder = [songID]
            currentIndex = 0
            return
        }
        manualUpNext.append(songID)
    }

    // MARK: - Manual Queue Management

    mutating func playManual(at index: Int) -> String? {
        guard manualUpNext.indices.contains(index) else { return nil }
        let selected = manualUpNext.remove(at: index)
        playingManualTrackID = selected
        return selected
    }

    @discardableResult
    mutating func removeManual(at index: Int) -> String? {
        guard manualUpNext.indices.contains(index) else { return nil }
        return manualUpNext.remove(at: index)
    }

    mutating func insertManual(_ id: String, at index: Int) {
        let clamped = min(max(0, index), manualUpNext.count)
        manualUpNext.insert(id, at: clamped)
    }

    mutating func moveManual(from source: IndexSet, to destination: Int) {
        manualUpNext.move(fromOffsets: source, toOffset: destination)
    }

    mutating func clearManual() {
        manualUpNext.removeAll()
    }

    // MARK: - Upcoming Queue Management

    @discardableResult
    mutating func removeUpcoming(at offset: Int) -> String? {
        let targetIndex = currentIndex + 1 + offset
        guard items.indices.contains(targetIndex) else { return nil }
        let removed = items.remove(at: targetIndex)
        if let origIdx = originalOrder.firstIndex(of: removed) {
            originalOrder.remove(at: origIdx)
        }
        return removed
    }

    mutating func insertUpcoming(_ id: String, at offset: Int) {
        let targetIndex = min(max(currentIndex + 1, currentIndex + 1 + offset), items.count)
        items.insert(id, at: targetIndex)
        originalOrder.append(id)
    }

    mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        let start = currentIndex + 1
        guard start < items.count else { return }
        var upcoming = Array(items[start...])
        upcoming.move(fromOffsets: source, toOffset: destination)
        items.replaceSubrange(start..<items.count, with: upcoming)
        if !isShuffled {
            originalOrder = items
        }
    }

    /// Toggles shuffle while keeping the currently playing track pinned at the current position.
    mutating func setShuffled(_ enabled: Bool, forceDisabled: Bool = false) {
        if forceDisabled {
            if isShuffled {
                let current = items.indices.contains(currentIndex) ? items[currentIndex] : nil
                items = originalOrder
                if let current, let idx = items.firstIndex(of: current) {
                    currentIndex = idx
                } else {
                    currentIndex = 0
                }
                isShuffled = false
            }
            return
        }

        guard enabled != isShuffled else { return }
        guard let current = items.indices.contains(currentIndex) ? items[currentIndex] : nil else {
            isShuffled = enabled
            return
        }

        if enabled {
            var remaining = originalOrder.filter { $0 != current }
            remaining.shuffle()
            items = [current] + remaining
            currentIndex = 0
            isShuffled = true
        } else {
            items = originalOrder
            currentIndex = items.firstIndex(of: current) ?? 0
            isShuffled = false
        }
    }

    /// Advances to the next track; returns nil if at the end with repeat off.
    mutating func moveNext() -> String? {
        if repeatMode == .one, let current = currentSongID {
            return current
        }
        if !manualUpNext.isEmpty {
            let next = manualUpNext.removeFirst()
            playingManualTrackID = next
            return next
        }
        playingManualTrackID = nil
        guard !items.isEmpty else { return nil }
        if currentIndex + 1 < items.count {
            currentIndex += 1
            return items[currentIndex]
        }
        if repeatMode == .all {
            currentIndex = 0
            return items[currentIndex]
        }
        return nil
    }

    /// Peek at the next song ID without advancing (used for gapless pre-scheduling).
    func peekNext() -> String? {
        if repeatMode == .one { return currentSongID }
        if let first = manualUpNext.first { return first }
        guard !items.isEmpty else { return nil }
        if currentIndex + 1 < items.count { return items[currentIndex + 1] }
        if repeatMode == .all { return items[0] }
        return nil
    }

    /// Moves to the previous track.
    mutating func movePrevious() -> String? {
        playingManualTrackID = nil
        guard !items.isEmpty else { return nil }
        if currentIndex > 0 {
            currentIndex -= 1
            return items[currentIndex]
        }
        if repeatMode == .all {
            currentIndex = items.count - 1
            return items[currentIndex]
        }
        return items[0]
    }

    mutating func jump(to index: Int) -> String? {
        guard items.indices.contains(index) else { return nil }
        playingManualTrackID = nil
        currentIndex = index
        return items[currentIndex]
    }

    mutating func clear() {
        sourcePlaylistURI = nil
        originalOrder = []
        items = []
        manualUpNext = []
        playingManualTrackID = nil
        currentIndex = 0
        isShuffled = false
    }
}
