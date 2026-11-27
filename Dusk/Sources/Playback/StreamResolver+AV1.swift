import Foundation
import VideoToolbox

/// Runtime capability is authoritative; simulator results describe the Mac,
/// never the named iPhone/iPad/Apple TV. Injected in routing/profile tests.
struct AV1PlaybackCapabilities: Sendable {
    let hardwareDecode: Bool
    let softwareDecode: Bool

    static let current = AV1PlaybackCapabilities(
        hardwareDecode: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1),
        softwareDecode: VLCKitBuildInfo.decodesAV1
    )
}

extension StreamResolver {
    static func containsAV1(_ media: PlexMedia) -> Bool {
        isAV1Codec(media.videoCodec) || media.parts.flatMap(\.streams).contains {
            $0.streamType == .video && isAV1Codec($0.codec)
        }
    }

    static func isAV1Codec(_ codec: String?) -> Bool {
        ["av1", "av01"].contains(codec?.lowercased() ?? "")
    }

    static func av1Decision(for media: PlexMedia, capabilities: AV1PlaybackCapabilities) -> Decision? {
        guard containsAV1(media) else { return nil }
        let videos = media.parts.flatMap(\.streams).filter { $0.streamType == .video }
        let supportedProfile = videos.allSatisfy {
            ($0.bitDepth ?? 8) <= 10 && $0.doviPresent != true && $0.doviProfile == nil && $0.doviBLCompatID == nil && $0.doviLevel == nil &&
                ($0.chromaSubsampling == nil || ["4:2:0", "420"].contains($0.chromaSubsampling!))
        }
        if capabilities.hardwareDecode && supportedProfile {
            // Inspect the complete container/audio/subtitle combination too.
            // Hardware AV1 must never fall into VLC because an MKV or a track
            // is incompatible with AVPlayer. Plex can package/convert tracks.
            let local = localAV1ContainerDecision(media)
            return Decision(engine: .avPlayer,
                            reason: local ? "AV1 hardware decode: native direct play" : "AV1 hardware decode requires Plex fMP4 remux",
                            requiresServerTranscode: !local)
        }
        // No hardware decoder: dav1d decodes every AV1 profile on the CPU.
        // Resolution, frame rate, bitrate, color and container are all
        // unrestricted — a file that stutters is a device limitation, not a
        // reason to transcode. A decode failure at runtime still falls back
        // to the Plex server stream.
        if capabilities.softwareDecode {
            return Decision(engine: .vlcKit, reason: "AV1 software decode: VLCKit dav1d")
        }
        return Decision(engine: .avPlayer,
                        reason: "AV1 requires Plex video conversion (no local decoder)",
                        requiresServerTranscode: true)
    }

    private static func localAV1ContainerDecision(_ media: PlexMedia) -> Bool {
        guard ["mp4", "mov", "m4v"].contains(media.container?.lowercased() ?? "") else { return false }
        let audio = media.parts.flatMap(\.streams).filter { $0.streamType == .audio }
        let audioCodecs = audio.isEmpty ? [media.audioCodec].compactMap { $0 } : audio.map { $0.codec ?? media.audioCodec ?? "" }
        return audioCodecs.allSatisfy { ["aac", "ac3", "eac3", "alac", "mp3", "flac"].contains($0.lowercased()) } &&
            media.parts.flatMap(\.streams).filter { $0.streamType == .subtitle }.allSatisfy {
                ["tx3g", "mov_text"].contains($0.codec?.lowercased() ?? "")
            }
    }

    static func canCopyAV1Audio(_ stream: PlexStream) -> Bool {
        ["aac", "eac3", "ac3", "flac", "alac", "mp3"].contains(stream.codec?.lowercased() ?? "")
    }

    static func canRemuxAV1(_ media: PlexMedia, capabilities: AV1PlaybackCapabilities = .current) -> Bool {
        containsAV1(media) && capabilities.hardwareDecode &&
            media.parts.flatMap(\.streams).filter { $0.streamType == .video }.allSatisfy {
                isAV1Codec($0.codec ?? media.videoCodec) && ($0.bitDepth ?? 8) <= 10 &&
                    $0.doviPresent != true && $0.doviProfile == nil && $0.doviBLCompatID == nil && $0.doviLevel == nil &&
                    ($0.chromaSubsampling == nil || ["4:2:0", "420"].contains($0.chromaSubsampling!))
            }
    }
}
