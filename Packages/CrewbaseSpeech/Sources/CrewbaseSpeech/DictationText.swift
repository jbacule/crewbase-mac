import Foundation

/// One piece of a live transcript. A volatile result is a guess that the next one replaces; a final one
/// is settled and stays.
public struct TranscriptUpdate: Sendable, Equatable {
    public var text: String
    public var isFinal: Bool

    public init(_ text: String, isFinal: Bool) {
        self.text = text
        self.isFinal = isFinal
    }

    public static func volatile(_ text: String) -> TranscriptUpdate { TranscriptUpdate(text, isFinal: false) }
    public static func final(_ text: String) -> TranscriptUpdate { TranscriptUpdate(text, isFinal: true) }
}

/// How live words go into a composer (PRD 7.21). The text already in the composer stays; the transcript is
/// added at the end with one space between, settled words first and the current guess after them. The
/// person can edit the composer while listening: their text becomes the new start and dictation goes on
/// after it. Cancel puts back what was there before.
public struct DictationText: Sendable, Equatable {
    /// The composer's text when dictation started (what Cancel restores).
    public let original: String
    /// The text before the transcript: the original, or the person's edit while listening.
    public private(set) var base: String
    /// Settled words since `base` was set.
    public private(set) var settled: String
    /// The current guess, replaced by the next update.
    public private(set) var volatile: String
    /// Remove Filler Words: "um" and "uh" are dropped from what's heard.
    public var removesFillers = false

    public init(original: String) {
        self.original = original
        self.base = original
        self.settled = ""
        self.volatile = ""
    }

    /// What the composer shows.
    public var composed: String {
        Self.join(Self.join(base, settled), volatile)
    }

    /// The words heard so far, without the composer's own text.
    public var transcript: String { Self.join(settled, volatile) }

    /// True once something was heard.
    public var heardAnything: Bool { !transcript.isEmpty }

    public mutating func apply(_ update: TranscriptUpdate) {
        var text = Self.clean(update.text)
        if removesFillers { text = FillerWords.remove(text) }
        if update.isFinal {
            settled = Self.join(settled, text)
            volatile = ""
        } else {
            volatile = text
        }
    }

    /// The composer changed. When it no longer matches `composed`, the person edited it: their text is the
    /// new start and the pending guess is dropped. Returns true when that happened.
    @discardableResult
    public mutating func composerChanged(to text: String) -> Bool {
        guard text != composed else { return false }
        base = text
        settled = ""
        volatile = ""
        return true
    }

    /// Stop: the guess is kept as if settled (the recognizer may not finalize it in time).
    public mutating func finish() {
        settled = Self.join(settled, volatile)
        volatile = ""
    }

    /// Joins two pieces with one space, unless either is empty, the first ends in whitespace (a new line
    /// the person typed) or the second starts with punctuation that hugs the word before it.
    public static func join(_ a: String, _ b: String) -> String {
        if b.isEmpty { return a }
        if a.isEmpty { return b }
        if let last = a.last, last.isWhitespace { return a + b }
        if let first = b.first, ".,!?;:)…%".contains(first) { return a + b }
        return a + " " + b
    }

    /// Collapses the recognizer's spacing: no leading or trailing whitespace, single spaces inside.
    public static func clean(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
    }
}

/// The composer's level meter: a microphone buffer's loudness mapped to 0…1.
public enum AudioLevel {
    /// Quieter than this (dBFS) reads as silence.
    public static let floor: Float = -55

    /// RMS of float samples.
    public static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// 0 at `floor` dBFS or below, 1 at 0 dBFS.
    public static func normalized(rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return min(max((db - floor) / -floor, 0), 1)
    }

    /// Smooths the meter: rises quickly, falls slowly.
    public static func smoothed(previous: Float, next: Float) -> Float {
        next > previous ? previous + (next - previous) * 0.6 : previous + (next - previous) * 0.15
    }
}

/// Audio and video files Crewbase transcribes (PRD 7.21).
public enum AudioFiles {
    public static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "aiff", "aif", "caf", "aac"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    public static func isTranscribable(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return audioExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    public static func isVideo(_ path: String) -> Bool {
        videoExtensions.contains((path as NSString).pathExtension.lowercased())
    }
}
