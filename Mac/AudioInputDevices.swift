import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

struct AudioInputDevice: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
}

enum AudioInputDevices {
    static func availableDevices() -> [AudioInputDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return session.devices
            .sorted { lhs, rhs in
                let order = lhs.localizedName.localizedCaseInsensitiveCompare(rhs.localizedName)
                if order != .orderedSame {
                    return order == .orderedAscending
                }
                return lhs.uniqueID < rhs.uniqueID
            }
            .map { AudioInputDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID = uid as CFString
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPointer,
                &dataSize,
                &deviceID
            )
        }
        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return nil
        }
        return deviceID
    }
}
