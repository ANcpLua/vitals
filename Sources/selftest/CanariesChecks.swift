import Foundation
import VitalsCore

/// Every bird and picture has words of its own, and each song is short, quiet and ends in silence.
func runCanariesChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL  canaries: \(message)"); exit(1) }
    }
    let birds = Canaries.birds, pictures = Canaries.pictures
    expect(Set(birds.map(\.plumage)) == Set(Canary.Plumage.allCases) && Set(birds.map(\.name)).count == birds.count,
           "a plumage has no bird, or two birds have one name")
    expect(Set(pictures.map(\.scene)) == Set(CanaryPicture.Scene.allCases) && Set(pictures.map(\.caption)).count == pictures.count
               && pictures.allSatisfy { !$0.caption.isEmpty && $0.text.hasSuffix(".") }, "a picture is missing or has no words")
    expect(Canaries.state(singing: true) != Canaries.state(singing: false), "singing and quiet read the same")
    expect(birds.indices.map { Canaries.start(ofBird: $0) } == birds.indices.map { Canaries.start(ofBird: $0) }.sorted()
               && Canaries.start(ofBird: 0) == 0, "the first bird waits, or they do not join in one by one")

    for bird in birds {
        let song = bird.song, seconds = CanaryNote.seconds(song)
        expect(seconds > 1 && seconds < Canaries.singingSeconds, "\(bird.name) sings \(seconds) s, longer than it counts as singing")
        expect(zip(song, song.dropFirst()).allSatisfy { $0.start + $0.length <= $1.start + 0.000_1 }, "\(bird.name) sings two notes at once")
        let samples = CanaryNote.samples(song, rate: 44_100)
        let loudest = samples.map(abs).max() ?? 0
        // Five of them together stay below half of full volume.
        expect(loudest > 0.05 && loudest < 0.1, "\(bird.name) is as loud as \(loudest)")
        expect(samples.suffix(400).allSatisfy { abs($0) < 0.001 }, "\(bird.name) ends with a click")
        let wav = CanaryNote.wav(song)
        expect(wav.count == 44 + samples.count * 2 && wav.prefix(4) == Data("RIFF".utf8), "the song of \(bird.name) is no WAV file")
    }
    expect(Set(birds.map { $0.song.map(\.from) }).count == birds.count, "two birds sing the same song")

    let paintings = CanaryPainting.all
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pictures/canaries").standardized
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    expect(Set(files) == Set(paintings.map(\.file)) && files.count == paintings.count, "the gallery and its folder differ: \(files.sorted())")
    expect(Set(paintings.map(\.caption)).count == paintings.count && paintings.allSatisfy { $0.text.hasSuffix(".") }, "a picture has no words of its own")
    expect(paintings.first?.file == "three-in-the-garden.jpg" && CanaryPainting.step(from: 0, by: -1) == paintings.count - 1
               && CanaryPainting.step(from: paintings.count - 1, by: 1) == 0 && CanaryPainting.place(2) == "3 of 9", "the gallery loses its order")

    let report = Canaries.report
    expect((birds.map(\.name) + pictures.flatMap { [$0.caption, $0.text] } + paintings.flatMap { [$0.caption, $0.text] } + [Canaries.headline, Canaries.hint, Canaries.dayTitle])
        .allSatisfy(report.contains), "the command leaves out words of the window")
    print("ok    canaries: five birds with a short quiet song each, six drawings, nine pictures, and the same words in the shell")
}
