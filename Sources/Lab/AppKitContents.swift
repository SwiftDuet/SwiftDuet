#if os(macOS)
    import AVKit

    extension AVPlayerView {
        /// Loads and plays `file` using AVKit's built-in controls, replacing any existing item.
        ///
        /// Playback starts automatically only if the view is still attached to a window after loading completes.
        ///
        /// - Parameter file: URL of the media file to play.
        /// - Returns: `true` if the asset is playable; otherwise `false` (leaving `player` set to `nil`).
        func playVideo(_ file: URL) async -> Bool {
            pauseVideo()
            player = nil
            let asset = AVURLAsset(url: file)
            guard await (try? asset.load(.isPlayable)) == true else {
                return false
            }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            self.player = player
            if window != nil {
                player.play()
            }
            return true
        }

        /// Pauses playback if a player item is loaded.
        func pauseVideo() {
            player?.pause()
        }
    }
#endif
