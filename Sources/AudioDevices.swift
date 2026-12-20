import CoreAudio
import AudioToolbox

/// A Core Audio input device (USB interface, built-in mic, Dante Virtual Soundcard, Loopback, etc.)
struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    let inputChannels: Int
}

enum AudioDevices {
    /// All devices that have at least one input channel.
    static func inputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id in
            let channels = inputChannelCount(id)
            guard channels > 0 else { return nil }
            return AudioInputDevice(id: id, name: name(of: id) ?? "Device \(id)", inputChannels: channels)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func name(of id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}


// MARK: - Input sources shown in the app (macOS audio devices + DeckLink direct)

enum InputKind: Hashable {
    case coreAudio(AudioDeviceID)
    case deckLink(String)          // DeckLinkBridge device identifier
    case timeshiftPlayer           // what a Timeshift Player on this Mac is playing out
}

struct InputSource: Identifiable, Hashable {
    let id: String
    let name: String
    let inputChannels: Int
    let kind: InputKind
}

extension AudioDevices {
    /// DeckLink inputs read directly through Blackmagic's API first, then every macOS audio input.
    static func allSources() -> [InputSource] {
        var sources: [InputSource] = []
        sources.append(InputSource(id: "ts:player", name: "Timeshift Player (this Mac)",
                                   inputChannels: TimeshiftAudioCapture.channelCount, kind: .timeshiftPlayer))
        for device in DLDeckLink.devices() where device.supportsCapture {
            let max = device.maxAudioChannels > 0 ? device.maxAudioChannels : 16
            sources.append(InputSource(
                id: "dl:" + device.identifier,
                name: "\(device.name) — DeckLink direct",
                inputChannels: DeckLinkAudioCapture.captureChannelCount(for: max),
                kind: .deckLink(device.identifier)))
        }
        for device in inputDevices() {
            sources.append(InputSource(id: "ca:\(device.id)", name: device.name,
                                       inputChannels: device.inputChannels, kind: .coreAudio(device.id)))
        }
        return sources
    }
}
