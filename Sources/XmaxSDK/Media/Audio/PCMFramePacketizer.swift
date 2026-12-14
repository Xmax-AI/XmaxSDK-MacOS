//
//  PCMFramePacketizer.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Packetizes continuous input or a finite file timeline into 10 ms mono PCM16 frames.
struct PCMFramePacketizer {

    /// A slice of decoded audio or a silent interval with no backing allocation.
    private struct Segment {

        /// The PCM bytes, or nil for silence.
        let data: Data?

        /// The first unconsumed sample in the segment.
        var start: Int

        /// The number of unconsumed samples.
        var count: Int
    }

    /// The size of one mono PCM16 sample.
    private static let sampleSize = MemoryLayout<Int16>.size

    /// The end of a finite playback cycle in samples, or nil for live input.
    private let totalSamples: Int?

    /// The buffered audio and silent intervals in presentation order.
    private var pending: [Segment] = []

    /// The next sample position for contiguous input.
    private var writeOffset = 0

    /// The first sample of the next output packet.
    private var readOffset = 0

    /// Creates a packetizer for continuous input or one packet-aligned playback cycle.
    init(
        totalSamples: Int? = nil
    ) {
        self.totalSamples = totalSamples
    }

    /// Appends contiguous PCM or places it at a file sample offset, filling gaps and trimming overlaps.
    mutating func append(
        _ data: Data,
        at sampleOffset: Int? = nil
    ) {
        let limit = totalSamples ?? Int.max
        let position = sampleOffset ?? writeOffset
        let available = data.count / Self.sampleSize
        guard available > 0, writeOffset < limit,
            position < limit, position > writeOffset - available
        else {
            return
        }

        appendSilence(until: position)
        let skipped = writeOffset - position
        let count = min(available - skipped, limit - writeOffset)
        pending.append(
            Segment(
                data: data,
                start: skipped,
                count: count
            )
        )
        writeOffset += count
    }

    /// Completes a finite cycle without carrying partial audio into the next one.
    mutating func finishWithSilence() {
        if let totalSamples { appendSilence(until: totalSamples) }
    }

    /// Returns one complete packet and the position of its first sample.
    mutating func nextFrame() -> (data: Data, sampleOffset: Int)? {
        let size = AudioFrame.samplesPerFrame
        guard writeOffset - readOffset >= size else { return nil }

        let offset = readOffset
        readOffset += size
        if pending[0].count == size,
            let data = pending[0].data, data.count == size * Self.sampleSize
        {
            pending.removeFirst()
            return (data, offset)
        }

        var packet = Data(count: size * Self.sampleSize)
        var filled = 0
        while filled < size {
            let count = min(size - filled, pending[0].count)
            if let data = pending[0].data {
                let start = data.startIndex + pending[0].start * Self.sampleSize
                let destination = filled * Self.sampleSize
                let bytes = count * Self.sampleSize
                packet.replaceSubrange(
                    destination..<destination + bytes,
                    with: data[start..<start + bytes]
                )
            }

            filled += count
            pending[0].start += count
            pending[0].count -= count
            if pending[0].count == 0 { pending.removeFirst() }
        }
        return (packet, offset)
    }

    /// Represents a gap by its length so long gaps do not allocate a matching buffer.
    private mutating func appendSilence(
        until position: Int
    ) {
        guard position > writeOffset else { return }
        pending.append(
            Segment(
                data: nil,
                start: 0,
                count: position - writeOffset
            )
        )
        writeOffset = position
    }
}
