import CoreAudio
import Foundation

/// Abstraction for querying whether the user is currently in an active voice call / mic session,
/// preventing spoken announcements from interrupting calls (`REQ-010`).
public protocol AudioActivityMonitorProtocol: Sendable {
    func isVoiceCallOrMicrophoneActive() async -> Bool
}

/// CoreAudio implementation checking whether the default macOS audio input device
/// is actively running somewhere (indicating an active call, meeting, or voice recording).
public final class CoreAudioDeviceMonitor: AudioActivityMonitorProtocol, Sendable {
    public init() {}

    public func isVoiceCallOrMicrophoneActive() async -> Bool {
        var defaultInputDeviceID = AudioDeviceID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)

        let deviceStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &defaultInputDeviceID
        )
        guard deviceStatus == noErr, defaultInputDeviceID != kAudioObjectUnknown else {
            return false
        }

        var isRunning: UInt32 = 0
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var runningSize = UInt32(MemoryLayout<UInt32>.size)

        let runningStatus = AudioObjectGetPropertyData(
            defaultInputDeviceID,
            &runningAddress,
            0,
            nil,
            &runningSize,
            &isRunning
        )
        guard runningStatus == noErr else {
            return false
        }
        return isRunning != 0
    }
}
