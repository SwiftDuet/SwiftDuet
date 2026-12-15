#if os(macOS)
    import AVKit

    extension AVPlayerView {
        /// Plays a file in the player, with AVKit's controls, in place of the one that it had.
        ///
        /// The video only starts if the view is still in a window once the system has looked at the file.
        ///
        /// - Parameter file: The file to play.
        /// - Returns: Whether the system can play it. If not, the player is left empty.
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

        /// Pauses the video, if there's one.
        func pauseVideo() {
            player?.pause()
        }
    }
#endif
