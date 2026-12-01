import AppKit
import CoreAudio
import CoreMediaIO
import SwiftUI

/// Watches whether any app is using the microphone or camera, using CoreAudio and
/// CoreMediaIO property listeners (event driven, no polling), and toggles input mute.
///
/// Reading "is running somewhere" and changing the input mute never records audio or video,
/// so this needs no microphone or camera permission.
@MainActor
final class PrivacyMonitor: ObservableObject {
    @Published private(set) var isMicInUse = false
    @Published private(set) var isCameraInUse = false
    @Published private(set) var isMicMuted = false
    @Published private(set) var canToggleMute = false

    var isActive: Bool { isMicInUse || isCameraInUse }

    private var inputDevice: AudioObjectID?
    /// Input volume saved when muting a device that has no mute control.
    private var savedInputVolume: Float32?

    private struct AudioListener {
        let object: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private struct CameraListener {
        let object: CMIOObjectID
        let address: CMIOObjectPropertyAddress
        let block: CMIOObjectPropertyListenerBlock
    }

    private var systemAudioListeners: [AudioListener] = []
    private var deviceAudioListeners: [AudioListener] = []
    private var systemCameraListeners: [CameraListener] = []
    private var deviceCameraListeners: [CameraListener] = []
    private var cameraDevices: [CMIOObjectID] = []
    private var isStarted = false

    private static let runningAddress = CoreAudioProperty.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
    private static let muteAddress = CoreAudioProperty.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)
    private static let volumeElements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let system = AudioObjectID(kAudioObjectSystemObject)
        if let listener = addAudioListener(system, CoreAudioProperty.address(kAudioHardwarePropertyDefaultInputDevice), { [weak self] in
            self?.attachInputDevice()
        }) {
            systemAudioListeners.append(listener)
        }
        attachInputDevice()

        let devicesAddress = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        if let listener = addCameraListener(CMIOObjectID(kCMIOObjectSystemObject), devicesAddress, { [weak self] in
            self?.attachCameras()
        }) {
            systemCameraListeners.append(listener)
        }
        attachCameras()
    }

    // MARK: Microphone

    func toggleMicMute() {
        guard let device = inputDevice else { return }
        let shouldMute = !isMicMuted

        if CoreAudioProperty.isSettable(device, Self.muteAddress) {
            CoreAudioProperty.set(device, Self.muteAddress, to: UInt32(shouldMute ? 1 : 0))
        } else if shouldMute {
            savedInputVolume = currentInputVolume(device) ?? 0.75
            setInputVolume(device, 0)
        } else {
            setInputVolume(device, savedInputVolume.map { max($0, 0.05) } ?? 0.75)
            savedInputVolume = nil
        }
        refreshMicrophone()
    }

    private func attachInputDevice() {
        deviceAudioListeners.forEach(removeAudioListener)
        deviceAudioListeners.removeAll()
        savedInputVolume = nil
        inputDevice = CoreAudioProperty.defaultDevice(input: true)

        if let device = inputDevice {
            var addresses = [Self.runningAddress, Self.muteAddress]
            addresses += Self.volumeElements.map {
                CoreAudioProperty.address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: $0)
            }
            for address in addresses where CoreAudioProperty.has(device, address) {
                if let listener = addAudioListener(device, address, { [weak self] in self?.refreshMicrophone() }) {
                    deviceAudioListeners.append(listener)
                }
            }
        }
        refreshMicrophone()
    }

    private func refreshMicrophone() {
        guard let device = inputDevice else {
            updateIfChanged(\.isMicInUse, false)
            updateIfChanged(\.isMicMuted, false)
            updateIfChanged(\.canToggleMute, false)
            return
        }

        let running = CoreAudioProperty.get(device, Self.runningAddress, as: UInt32.self, default: 0) ?? 0
        updateIfChanged(\.isMicInUse, running != 0)

        if let mute = CoreAudioProperty.get(device, Self.muteAddress, as: UInt32.self, default: 0),
           CoreAudioProperty.isSettable(device, Self.muteAddress) {
            updateIfChanged(\.isMicMuted, mute != 0)
            updateIfChanged(\.canToggleMute, true)
        } else {
            let volume = currentInputVolume(device)
            updateIfChanged(\.isMicMuted, volume.map { $0 <= 0.001 } ?? false)
            updateIfChanged(\.canToggleMute, settableVolumeElements(device).isEmpty == false)
        }
    }

    private func settableVolumeElements(_ device: AudioObjectID) -> [AudioObjectPropertyAddress] {
        Self.volumeElements
            .map { CoreAudioProperty.address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: $0) }
            .filter { CoreAudioProperty.isSettable(device, $0) }
    }

    private func currentInputVolume(_ device: AudioObjectID) -> Float32? {
        settableVolumeElements(device).lazy
            .compactMap { CoreAudioProperty.get(device, $0, as: Float32.self, default: 0) }
            .first
    }

    private func setInputVolume(_ device: AudioObjectID, _ volume: Float32) {
        for address in settableVolumeElements(device) {
            CoreAudioProperty.set(device, address, to: volume)
        }
    }

    // MARK: Camera

    private func attachCameras() {
        deviceCameraListeners.forEach(removeCameraListener)
        deviceCameraListeners.removeAll()
        cameraDevices = Self.cameraDeviceIDs()

        let runningAddress = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for device in cameraDevices {
            if let listener = addCameraListener(device, runningAddress, { [weak self] in self?.refreshCamera() }) {
                deviceCameraListeners.append(listener)
            }
        }
        refreshCamera()
    }

    private func refreshCamera() {
        var address = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        let inUse = cameraDevices.contains { device in
            var running: UInt32 = 0
            var used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running)
            return status == noErr && running != 0
        }
        updateIfChanged(\.isCameraInUse, inUse)
    }

    private static func cameraDeviceIDs() -> [CMIOObjectID] {
        var address = cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }

        let count = Int(size) / MemoryLayout<CMIOObjectID>.size
        var devices = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        let status = devices.withUnsafeMutableBytes { buffer in
            CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, buffer.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func cameraAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: selector,
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    // MARK: Listener plumbing

    private func addAudioListener(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        _ handler: @escaping @MainActor () -> Void
    ) -> AudioListener? {
        var address = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        guard AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return nil }
        return AudioListener(object: object, address: address, block: block)
    }

    private func removeAudioListener(_ listener: AudioListener) {
        var address = listener.address
        AudioObjectRemovePropertyListenerBlock(listener.object, &address, .main, listener.block)
    }

    private func addCameraListener(
        _ object: CMIOObjectID,
        _ address: CMIOObjectPropertyAddress,
        _ handler: @escaping @MainActor () -> Void
    ) -> CameraListener? {
        var address = address
        let block: CMIOObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        guard CMIOObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return nil }
        return CameraListener(object: object, address: address, block: block)
    }

    private func removeCameraListener(_ listener: CameraListener) {
        var address = listener.address
        CMIOObjectRemovePropertyListenerBlock(listener.object, &address, .main, listener.block)
    }

    private func updateIfChanged(_ keyPath: ReferenceWritableKeyPath<PrivacyMonitor, Bool>, _ value: Bool) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}

// MARK: - Views

/// Orange dot for the microphone and green dot for the camera, matching macOS's own
/// recording indicators. Tapping it toggles the microphone mute.
struct PrivacyIndicator: View {
    @ObservedObject var privacy: PrivacyMonitor

    var body: some View {
        if privacy.isActive {
            Button {
                privacy.toggleMicMute()
            } label: {
                HStack(spacing: 3) {
                    if privacy.isCameraInUse {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                    }
                    if privacy.isMicInUse {
                        if privacy.isMicMuted {
                            Image(systemName: "mic.slash.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.orange)
                        } else {
                            Circle().fill(Color.orange).frame(width: 6, height: 6)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 16)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!privacy.canToggleMute)
            .help(privacy.isMicMuted ? "Unmute microphone" : "Mute microphone")
            .transition(.scale.combined(with: .opacity))
        }
    }
}

struct PrivacyStatusRow: View {
    @ObservedObject var privacy: PrivacyMonitor

    var body: some View {
        HStack(spacing: 12) {
            statusLabel(
                symbol: privacy.isMicMuted ? "mic.slash.fill" : "mic.fill",
                text: privacy.isMicInUse ? (privacy.isMicMuted ? "Mic muted" : "Mic in use") : (privacy.isMicMuted ? "Mic muted" : "Mic idle"),
                tint: privacy.isMicInUse ? .orange : .white.opacity(0.5)
            )
            statusLabel(
                symbol: "video.fill",
                text: privacy.isCameraInUse ? "Camera on" : "Camera off",
                tint: privacy.isCameraInUse ? .green : .white.opacity(0.5)
            )
            Spacer(minLength: 4)
            Button(privacy.isMicMuted ? "Unmute Mic" : "Mute Mic") {
                withAnimation(NotchViewModel.spring) { privacy.toggleMicMute() }
            }
            .buttonStyle(ChipButtonStyle(tint: privacy.isMicMuted ? .orange : .white, isSelected: privacy.isMicMuted))
            .disabled(!privacy.canToggleMute)
        }
    }

    private func statusLabel(symbol: String, text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
        }
    }
}
