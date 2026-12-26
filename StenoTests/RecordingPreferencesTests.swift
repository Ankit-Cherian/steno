import Foundation
import StenoKit
import Testing
@testable import Steno

@Suite("Recording preferences")
struct RecordingPreferencesTests {
    @Test("New installs follow the system input")
    func defaultFollowsSystem() {
        #expect(AppPreferences.default.recording.inputDeviceID == nil)
    }

    @Test("A chosen microphone round-trips", arguments: ["BuiltInMicrophoneDevice", "AppleUSBAudioEngine:Vendor:Mic:1234:1"])
    func roundTrip(deviceID: String) throws {
        var preferences = AppPreferences.default
        preferences.recording.inputDeviceID = deviceID
        let data = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
        #expect(decoded.recording.inputDeviceID == deviceID)
        #expect(decoded == preferences)
    }

    @Test("Following the system input writes no device")
    func followSystemWritesNoDevice() throws {
        let data = try JSONEncoder().encode(AppPreferences.default)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("inputDeviceID"))
        #expect(try JSONDecoder().decode(AppPreferences.self, from: data).recording.inputDeviceID == nil)
    }

    @Test("A file without the recording section follows the system input")
    func missingSection() throws {
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8))
        #expect(decoded.recording.inputDeviceID == nil)
    }

    @Test("An unreadable recording section falls back without affecting the rest")
    func unreadableSection() throws {
        let data = Data(#"{"recording":{"inputDeviceID":42},"media":{"pauseDuringHandsFree":false}}"#.utf8)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
        #expect(decoded.recording.inputDeviceID == nil)
        #expect(decoded.media.pauseDuringHandsFree == false)
    }

    @Test("Settings saved before the overlay could move have it at the top center; a place that can't be read is dropped alone")
    func overlayPlaces() throws {
        func decode(_ json: String) throws -> AppPreferences { try JSONDecoder().decode(AppPreferences.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"recording":{"inputDeviceID":"USB","captions":true}}"#).recording.overlayPlaces == nil)
        #expect(try String(data: JSONEncoder().encode(AppPreferences.default), encoding: .utf8)?.contains("overlayPlaces") == false)

        let place = OverlayPlace(across: 0.25, inward: 0.5, isLow: true)
        let mixed = try decode(#"""
        {"recording":{"inputDeviceID":"USB","captions":true,"overlayPlaces":{
          "A":{"across":0.25,"inward":0.5,"isLow":true},"B":{"across":7,"inward":0.5,"isLow":true},"C":"left","D":null}}}
        """#)
        #expect(mixed.recording.overlayPlaces == ["A": place])
        #expect(mixed.recording.inputDeviceID == "USB" && mixed.recording.captions == true)
        for damaged in ["7", "\"top\"", "[]", "{}", "null", #"{"A":{}}"#] {
            let read = try decode(#"{"recording":{"inputDeviceID":"USB","captions":true,"overlayPlaces":\#(damaged)}}"#)
            #expect(read.recording == .init(inputDeviceID: "USB", captions: true), "\(damaged)")
        }
        let again = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(mixed))
        #expect(again == mixed)
    }

    @Test("The overlay's size and display are read alone, and one that can't be read is dropped alone")
    func overlaySizeAndDisplay() throws {
        func decode(_ json: String) throws -> AppPreferences.Recording {
            try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"recording":{"inputDeviceID":"USB",\#(json)}}"#.utf8)).recording
        }
        #expect(try decode(#""captions":true"#).overlayArrangement == nil)
        let all = try decode(#""overlaySize":{"width":0.25,"isMini":true},"overlayDisplay":"A""#)
        #expect(all.overlayArrangement == OverlayArrangement(size: OverlaySize(width: 0.25, isMini: true), display: "A"))
        for damaged in ["7", #"{"width":3,"isMini":false}"#, #"{"width":0.5}"#, "null"] {
            let read = try decode(#""overlaySize":\#(damaged),"overlayDisplay":"A""#)
            #expect(read == .init(inputDeviceID: "USB", overlayDisplay: "A"), "\(damaged)")
        }
        #expect(try decode(#""overlaySize":{"width":0.25,"isMini":true},"overlayDisplay":4"#).overlayArrangement == OverlayArrangement(size: OverlaySize(width: 0.25, isMini: true)))
        // Nothing is written for an overlay that is as it always was.
        var recording = all
        recording.overlayArrangement = OverlayArrangement()
        #expect(recording == .init(inputDeviceID: "USB"))
        let text = try String(data: JSONEncoder().encode(AppPreferences.default), encoding: .utf8)
        #expect(text?.contains("overlay") == false)
    }

    @Test("An empty saved choice is normalized to following the system input")
    func emptyNormalizes() {
        var preferences = AppPreferences.default
        preferences.recording.inputDeviceID = ""
        preferences.normalize()
        #expect(preferences.recording.inputDeviceID == nil)
    }

    @Test("Release 1.0.0 reads a file that names a microphone")
    func releasedDecoderReadsChosenDevice() throws {
        var preferences = AppPreferences.default
        preferences.recording.inputDeviceID = "BuiltInMicrophoneDevice"
        preferences.media.pauseDuringPressToTalk = false
        let data = try JSONEncoder().encode(preferences)
        #expect(String(data: data, encoding: .utf8)?.contains("\"inputDeviceID\"") == true)

        let released = try JSONDecoder().decode(Released100Preferences.Preferences.self, from: data)
        #expect(released.media.pauseDuringPressToTalk == false)
        #expect(released.dictation.modelPath == preferences.dictation.modelPath)

        let legacy = try JSONDecoder().decode(LegacyV0110Preferences.self, from: data)
        #expect(legacy.media.pauseDuringPressToTalk == false)
    }
}
