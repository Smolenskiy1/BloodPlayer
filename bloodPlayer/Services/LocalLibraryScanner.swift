import AVFoundation
import Foundation

/// Scans user-selected local folders via Security-Scoped Bookmarks and extracts audio metadata.
actor LocalLibraryScanner {
    static let shared = LocalLibraryScanner()

    private let supportedExtensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "caf", "ogg"
    ]

    func scanFolders(bookmarks: [Data]) async -> [Song] {
        var songs: [Song] = []
        var seenURIs = Set<String>()

        // Always include the entire app Documents folder (so files dropped via
        // Files app -> On My iPhone -> bloodPlayer are picked up automatically)
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let downloaded = await scanDirectory(url: docs, seenURIs: &seenURIs)
            songs.append(contentsOf: downloaded)
        }

        for bookmark in bookmarks {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                continue
            }

            let started = url.startAccessingSecurityScopedResource()
            defer {
                if started {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let folderSongs = await scanDirectory(url: url, seenURIs: &seenURIs)
            songs.append(contentsOf: folderSongs)
        }

        return songs
    }

    private func collectAudioURLs(in url: URL) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return [] }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var urls: [URL] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if supportedExtensions.contains(ext) {
                urls.append(fileURL)
            }
        }
        return urls
    }

    private func scanDirectory(url: URL, seenURIs: inout Set<String>) async -> [Song] {
        var results: [Song] = []
        for fileURL in collectAudioURLs(in: url) {
            let uri = fileURL.absoluteString
            guard !seenURIs.contains(uri) else { continue }
            seenURIs.insert(uri)

            if let song = await extractMetadata(from: fileURL) {
                results.append(song)
            }
        }
        return results
    }

    private func extractMetadata(from url: URL) async -> Song? {
        let asset = AVURLAsset(url: url)
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        var title = fallbackTitle
        var artist = "Локальный файл"
        var album = ""
        var durationMs = 0
        var coverRef: String?
        var isExplicit: Bool? = nil

        if let duration = try? await asset.load(.duration), duration.isNumeric {
            let secs = CMTimeGetSeconds(duration)
            if secs.isFinite && secs > 0 {
                durationMs = Int(secs * 1000)
            }
        }

        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let val = try? await item.load(.stringValue), !val.isEmpty {
                        title = val
                    }
                case .commonKeyArtist:
                    if let val = try? await item.load(.stringValue), !val.isEmpty {
                        artist = val
                    }
                case .commonKeyAlbumName:
                    if let val = try? await item.load(.stringValue), !val.isEmpty {
                        album = val
                    }
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue), !data.isEmpty {
                        let key = "local_art:\(url.absoluteString)"
                        await CoverCache.shared.storeRawData(data, forKey: key)
                        coverRef = key
                    }
                default:
                    break
                }
            }
        }

        if let allMetadata = try? await asset.load(.metadata) {
            for item in allMetadata {
                let isContentRating = item.identifier == .iTunesMetadataContentRating
                    || (item.key as? String) == AVMetadataKey.iTunesMetadataKeyContentRating.rawValue
                if isContentRating {
                    if let num = try? await item.load(.numberValue) {
                        let v = num.intValue
                        if v == 1 || v == 4 {
                            isExplicit = true
                            break
                        }
                    } else if let str = try? await item.load(.stringValue) {
                        let lower = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if lower == "1" || lower == "4" || lower == "explicit" {
                            isExplicit = true
                            break
                        }
                    }
                    continue
                }

                let extraInfo = (try? await item.load(.extraAttributes))?[.info] as? String
                let keyString = (item.key as? String) ?? ""
                if (extraInfo?.uppercased().contains("ITUNESADVISORY") == true)
                    || keyString.uppercased().contains("ITUNESADVISORY") {
                    if let str = try? await item.load(.stringValue),
                       str.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                        isExplicit = true
                        break
                    } else if let num = try? await item.load(.numberValue), num.intValue == 1 {
                        isExplicit = true
                        break
                    }
                }
            }
        }

        let losslessExts: Set<String> = ["flac", "alac", "wav", "aiff", "aif"]
        let isLossless: Bool? = losslessExts.contains(url.pathExtension.lowercased()) ? true : nil

        return Song(
            id: url.absoluteString,
            uri: url.absoluteString,
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            coverRef: coverRef,
            isExplicit: isExplicit,
            isLossless: isLossless
        )
    }
}
