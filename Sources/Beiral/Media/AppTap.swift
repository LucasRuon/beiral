import CoreAudio
import Foundation

/// Volume de um app: um "process tap" do CoreAudio silencia o app na saída e entrega o som dele a um aparelho
/// agregado privado, que o devolve à mesma saída multiplicado pelo ganho. Enquanto o objeto existir o ajuste vale;
/// se o Beiral sair ou cair, o macOS desfaz o tap e o app volta ao volume normal.
final class AppTap {
    let objects: [AudioObjectID]
    let outputUID: String

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    /// Alvo e valor em uso: lidos na thread de áudio, escritos na principal.
    private let target = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let applied = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    var gain: Float {
        get { target.pointee }
        set { target.pointee = newValue }
    }

    init?(objects: [AudioObjectID], outputUID: String, gain: Float) {
        self.objects = objects
        self.outputUID = outputUID
        target.initialize(to: gain)
        applied.initialize(to: gain)

        let description = CATapDescription(stereoMixdownOfProcesses: objects)
        description.name = "Beiral"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return nil }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Beiral volume",
            kAudioAggregateDeviceUIDKey: AudioOutput.privatePrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate) == noErr else { return nil }

        let target = target, applied = applied
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { _, input, _, output, _ in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let outputs = UnsafeMutableAudioBufferListPointer(output)
            // O tap vem depois das entradas do próprio aparelho.
            AppTap.render(inputs.last, into: outputs, from: applied.pointee, to: target.pointee)
            applied.pointee = target.pointee
        }
        guard status == noErr, let proc else { return nil }
        useOnlyTapInput(proc)
        guard AudioDeviceStart(aggregate, proc) == noErr else { return nil }
    }

    deinit {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        target.deallocate()
        applied.deallocate()
    }

    /// Um fone USB tem microfone no mesmo aparelho: desliga as entradas dele para não abrir o microfone.
    private func useOnlyTapInput(_ proc: AudioDeviceIOProcID) {
        let streams = CoreAudioProperty.objects(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).count
        guard streams > 1 else { return }
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (streams - 1) * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(streams)
        let flags = raw.advanced(by: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!)
            .assumingMemoryBound(to: UInt32.self)
        for i in 0..<streams { flags[i] = i == streams - 1 ? 1 : 0 }
        var a = CoreAudioProperty.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(aggregate, &a, 0, nil, UInt32(size), raw)
    }

    /// Copia o estéreo do tap para os dois primeiros canais da saída (intercalados ou um por buffer), indo do ganho
    /// `from` ao `to` ao longo do bloco para não estalar. Saída mono recebe a média; canais a mais ficam mudos.
    static func render(_ input: AudioBuffer?, into outputs: UnsafeMutableAudioBufferListPointer, from: Float, to: Float) {
        for o in outputs { if let d = o.mData { memset(d, 0, Int(o.mDataByteSize)) } }
        guard let input, let source = input.mData?.assumingMemoryBound(to: Float.self) else { return }
        let inChannels = max(Int(input.mNumberChannels), 1)
        let inFrames = Int(input.mDataByteSize) / (MemoryLayout<Float>.size * inChannels)
        let total = outputs.reduce(0) { $0 + Int($1.mNumberChannels) }
        var channel = 0
        for o in outputs {
            let n = Int(o.mNumberChannels)
            defer { channel += n }
            guard n > 0, let d = o.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frames = min(inFrames, Int(o.mDataByteSize) / (MemoryLayout<Float>.size * n))
            guard frames > 0 else { continue }
            for c in 0..<n where channel + c < 2 {
                let side = min(channel + c, inChannels - 1)
                for f in 0..<frames {
                    let gain = from + (to - from) * Float(f + 1) / Float(frames)
                    let sample = total == 1 && inChannels > 1
                        ? (source[f * inChannels] + source[f * inChannels + 1]) / 2
                        : source[f * inChannels + side]
                    d[f * n + c] = sample * gain
                }
            }
        }
    }
}
