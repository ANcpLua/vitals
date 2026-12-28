import Foundation

/// A window for good vibes: five drawn canaries that sing when they are pressed, and six pictures of their day.
/// What they are called, what each one sings and how long is decided here, for the window and for `vitals canaries`.
public enum Canaries {
    public static let headline = "The sun is still shining here"
    public static let hint = "Click a bird and it sings for you."
    public static let singAll = "Let them all sing"
    public static let dayTitle = "A canary's day"

    /// Left to right on the branch.
    public static let birds: [Canary] = [
        Canary(.lemon, "Lemon yellow canary", pitch: 1, trills: 9),
        Canary(.orange, "Orange canary", pitch: 0.86, trills: 10),
        Canary(.crested, "Canary with a crest", pitch: 1.12, trills: 11),
        Canary(.white, "White canary", pitch: 0.94, trills: 12),
        Canary(.pied, "Pied canary", pitch: 1.05, trills: 13)
    ]

    /// Morning to night.
    public static let pictures: [CanaryPicture] = [
        CanaryPicture(.bath, "Morning bath", "A yellow canary splashes in a blue bowl."),
        CanaryPicture(.flight, "A round in the sky", "An orange canary flies past the sun."),
        CanaryPicture(.seeds, "Seeds for lunch", "A pied canary picks seeds from a sunflower."),
        CanaryPicture(.cuddle, "Afternoon cuddles", "Two canaries sit close together under a heart."),
        CanaryPicture(.nest, "Hungry little ones", "Three chicks open their beaks in the nest."),
        CanaryPicture(.sleep, "Sleep well", "A yellow canary sleeps under the moon.")
    ]

    /// How long a bird counts as singing: its song, then a moment until the last note has risen.
    public static let singingSeconds = 2.1
    /// When each bird starts after a press on `singAll`, so that they join in one after the other.
    public static func start(ofBird index: Int) -> Double { Double(index) * 0.45 }

    /// What VoiceOver reads as a bird's state.
    public static func state(singing: Bool) -> String { singing ? "singing" : "quiet" }

    /// The window in words.
    public static var report: String {
        func row(_ name: String, _ text: String) -> String {
            "  " + name + String(repeating: " ", count: max(2, 22 - name.count)) + text
        }
        return ([headline + ". " + hint, "", "Birds"]
            + birds.map { row($0.name, String(format: "%d notes in %.1f s", $0.song.count, CanaryNote.seconds($0.song))) }
            + ["", dayTitle]
            + pictures.map { row($0.caption, $0.text) }
            + ["", CanaryPainting.credit]
            + CanaryPainting.all.map { row($0.caption, $0.text) }).joined(separator: "\n")
    }
}

public struct Canary: Sendable {
    public enum Plumage: Sendable, CaseIterable { case lemon, orange, crested, white, pied }

    public let plumage: Plumage
    public let name: String
    public let song: [CanaryNote]

    init(_ plumage: Plumage, _ name: String, pitch: Double, trills: Int) {
        self.plumage = plumage
        self.name = name
        song = CanaryNote.song(pitch: pitch, trills: trills)
    }
}

public struct CanaryPicture: Sendable {
    public enum Scene: Sendable, CaseIterable { case bath, flight, seeds, cuddle, nest, sleep }

    public let scene: Scene
    public let caption: String
    public let text: String

    init(_ scene: Scene, _ caption: String, _ text: String) {
        self.scene = scene
        self.caption = caption
        self.text = text
    }
}

/// A picture of the gallery. Alexander had them made with Gemini and chose them (2026-12-28). They are shown whole and as they are.
public struct CanaryPainting: Sendable {
    /// In `pictures/canaries` of the checkout and `Resources/canaries` of the app.
    public let file: String
    public let caption: String
    public let text: String

    init(_ name: String, _ caption: String, _ text: String) {
        file = name + ".jpg"
        self.caption = caption
        self.text = text
    }

    public static let credit = "Pictures made with Google Gemini"

    public static let all: [CanaryPainting] = [
        CanaryPainting("three-in-the-garden", "Three in the garden", "Three yellow canaries on a mossy branch with apple blossom, a bird bath below."),
        CanaryPainting("on-the-apple-branch", "On the apple branch", "A yellow canary sings between apple blossoms, a garden gate behind it."),
        CanaryPainting("on-the-sunflower", "On the sunflower", "A canary sings on a big sunflower, and a ladybird walks on a petal."),
        CanaryPainting("morning-song", "Morning song", "A yellow canary sings on a branch in the morning light."),
        CanaryPainting("singing-together", "Singing together", "Five birds in five colours sing under a big golden sun, and notes fly up."),
        CanaryPainting("five-friends", "Five friends", "Five birds in five colours sit on a branch above a flowering meadow."),
        CanaryPainting("spring-hills", "Spring hills", "Five birds on a flowering branch before green hills."),
        CanaryPainting("sunny-meadow", "Sunny meadow", "Five birds on a flowering branch under a bright sun."),
        CanaryPainting("old-postcard", "Old postcard", "Five birds on a flowering branch in the brown tones of an old card.")
    ]

    /// After the last comes the first.
    public static func step(from index: Int, by step: Int) -> Int { (index + step + all.count) % all.count }
    public static func place(_ index: Int) -> String { "\(index + 1) of \(all.count)" }
}

/// One whistle that glides from one pitch to another, swells and fades.
public struct CanaryNote: Equatable, Sendable {
    public let start: Double
    public let length: Double
    public let from: Double
    public let to: Double
    /// 0 to 1, quiet on purpose.
    public let volume: Double

    /// Two calls, a trill, and a long last call.
    static func song(pitch: Double, trills: Int) -> [CanaryNote] {
        var notes: [CanaryNote] = []
        var time = 0.03
        func add(_ from: Double, _ to: Double, _ length: Double, _ volume: Double, pause: Double) {
            notes.append(CanaryNote(start: time, length: length, from: from * pitch, to: to * pitch, volume: volume))
            time += length + pause
        }
        add(2_600, 3_300, 0.14, 0.07, pause: 0.05)
        add(3_300, 2_700, 0.14, 0.07, pause: 0.06)
        for trill in 0..<trills {
            let up = trill % 2 == 1
            add(up ? 3_000 : 3_500, up ? 3_400 : 2_900, 0.06, 0.055, pause: trill == trills - 1 ? 0.062 : 0.012)
        }
        add(2_500, 3_700, 0.22, 0.06, pause: 0)
        return notes
    }

    public static func seconds(_ song: [CanaryNote]) -> Double { song.last.map { $0.start + $0.length } ?? 0 }

    /// The song as sound, -1 to 1.
    public static func samples(_ song: [CanaryNote], rate: Double) -> [Double] {
        let silence = 0.000_1
        var samples = [Double](repeating: 0, count: Int((seconds(song) + 0.02) * rate))
        for note in song {
            var phase = 0.0
            let first = Int(note.start * rate)
            for index in 0..<Int(note.length * rate) where first + index < samples.count {
                let part = Double(index) / rate / note.length
                // The ear hears pitch and loudness as ratios, so both glide by ratio.
                let swell = part < 0.3 ? part / 0.3 : (1 - part) / 0.7
                samples[first + index] += sin(phase) * silence * pow(note.volume / silence, swell)
                phase += 2 * Double.pi * note.from * pow(note.to / note.from, part) / rate
            }
        }
        return samples
    }

    /// The song as a WAV file: 16 bit, one channel.
    public static func wav(_ song: [CanaryNote], rate: Int = 44_100) -> Data {
        let samples = samples(song, rate: Double(rate)).map { Int16(max(-1, min(1, $0)) * Double(Int16.max)) }
        var data = Data()
        func put<Number: FixedWidthInteger>(_ number: Number) { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); put(36 + bytes); data.append(Data("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(Data("data".utf8)); put(bytes)
        samples.forEach { put($0) }
        return data
    }
}
