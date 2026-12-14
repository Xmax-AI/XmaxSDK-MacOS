//
//  VideoFileAudio.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

@preconcurrency import AVFoundation
import Foundation

/// Decodes file audio into mono PCM16 without boosting correlated stereo channels.
enum VideoFileAudio {

    /// Resamples the track at the RTC rate while keeping stereo samples separate until mixing.
    static func output(
        for track: AVAssetTrack
    ) async throws -> AVAssetReaderAudioMixOutput {
        let descriptions = try await track.load(.formatDescriptions)
        let stereo = descriptions.first.flatMap {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame
        } == 2
        return AVAssetReaderAudioMixOutput(
            audioTracks: [track],
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: AudioFrame.sampleRate,
                AVNumberOfChannelsKey: stereo ? 2 : 1,
                AVLinearPCMBitDepthKey: stereo ? 32 : 16,
                AVLinearPCMIsFloatKey: stereo,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        )
    }

    /// Averages stereo samples before quantization so identical channels retain their level.
    static func monoPCM(
        from sample: CMSampleBuffer
    ) throws -> Data {
        let count = CMSampleBufferGetNumSamples(sample)
        return try sample.withAudioBufferList { buffers, _ in
            guard buffers.count == 1, let buffer = buffers.first, let bytes = buffer.mData,
                count > 0, buffer.mNumberChannels == 1 || buffer.mNumberChannels == 2,
                Int(buffer.mDataByteSize) == count * (buffer.mNumberChannels == 1 ? 2 : 8)
            else {
                throw XmaxError(
                    code: .mediaError,
                    message: "The decoded audio buffer is invalid"
                )
            }
            if buffer.mNumberChannels == 1 {
                return Data(
                    bytes: bytes,
                    count: Int(buffer.mDataByteSize)
                )
            }

            let stereo = bytes.assumingMemoryBound(to: Float.self)
            var pcm = Data(count: count * MemoryLayout<Int16>.size)
            pcm.withUnsafeMutableBytes { raw in
                let mono = raw.bindMemory(to: Int16.self)
                for index in 0..<count {
                    let value = (stereo[index * 2] + stereo[index * 2 + 1]) * 0.5
                    mono[index] = Int16(max(-32_768, min(32_767, (value * 32_768).rounded())))
                }
            }
            return pcm
        }
    }
}
