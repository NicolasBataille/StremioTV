import CoreMedia
import Foundation

extension VideoFormat {
    /// Images par seconde ; 23,976 quand le fichier ne le dit pas.
    var frameRate: Float {
        frameDurationNs.flatMap { $0 > 0 ? Float(1e9 / Double($0)) : nil } ?? 23.976
    }

    /// Description pour choisir le mode de la télé.
    var formatDescription: CMFormatDescription? {
        var atoms: [String: Data] = ["hvcC": hevc]
        if let dolbyVision { atoms[dolbyVision.name] = dolbyVision.data }
        var extensions: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms]
        switch color.transfer {
        case 16: extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case 18: extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        default: break
        }
        if color.primaries == 9 { extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_2020 }
        if color.matrix == 9 { extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 }
        var description: CMFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: tag == "dvh1" ? kCMVideoCodecType_DolbyVisionHEVC : kCMVideoCodecType_HEVC,
            width: Int32(clamping: width), height: Int32(clamping: height), extensions: extensions as CFDictionary,
            formatDescriptionOut: &description
        )
        return description
    }
}

/// Couleur annoncée par la vidéo elle-même, quand le fichier ne la répète pas.
enum HEVCColor {
    static func read(from configuration: Data) -> MatroskaFile.Color {
        var color = MatroskaFile.Color()
        let sets = parameterSets(configuration)
        guard sets.count >= 3 else { return color }
        var description: CMFormatDescription?
        let arrays = sets.map { [UInt8]($0) }
        withPointers(arrays) { pointers in
            _ = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: arrays.count, parameterSetPointers: pointers,
                parameterSetSizes: arrays.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description
            )
        }
        guard let description else { return color }
        func code(_ key: CFString, _ codes: [(CFString, UInt64)]) -> UInt64? {
            guard let value = CMFormatDescriptionGetExtension(description, extensionKey: key) as? String else { return nil }
            return codes.first { $0.0 as String == value }?.1
        }
        color.transfer = code(kCMFormatDescriptionExtension_TransferFunction, [
            (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ, 16), (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG, 18),
            (kCMFormatDescriptionTransferFunction_ITU_R_709_2, 1),
        ])
        color.primaries = code(kCMFormatDescriptionExtension_ColorPrimaries, [
            (kCMFormatDescriptionColorPrimaries_ITU_R_2020, 9), (kCMFormatDescriptionColorPrimaries_ITU_R_709_2, 1),
        ])
        color.matrix = code(kCMFormatDescriptionExtension_YCbCrMatrix, [
            (kCMFormatDescriptionYCbCrMatrix_ITU_R_2020, 9), (kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2, 1),
        ])
        return color
    }

    /// Les tableaux restent en vie pendant tout l'appel.
    private static func withPointers(_ arrays: [[UInt8]], _ body: ([UnsafePointer<UInt8>]) -> Void) {
        func next(_ index: Int, _ pointers: [UnsafePointer<UInt8>]) {
            guard index < arrays.count else { return body(pointers) }
            arrays[index].withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress { next(index + 1, pointers + [base]) }
            }
        }
        next(0, [])
    }

    /// VPS, SPS et PPS de la boîte `hvcC`.
    private static func parameterSets(_ configuration: Data) -> [Data] {
        var bytes = EBML(configuration)
        guard bytes.take(22) != nil, let count = bytes.byte() else { return [] }
        var sets: [Data] = []
        for _ in 0 ..< count {
            guard let type = bytes.byte(), let units = bytes.take(2) else { return sets }
            for _ in 0 ..< units.reduce(0, { $0 << 8 | Int($1) }) {
                guard let length = bytes.take(2), let unit = bytes.take(length.reduce(0) { $0 << 8 | Int($1) }) else { return sets }
                if (32...34).contains(type & 0x3F) { sets.append(unit) }
            }
        }
        return sets
    }
}

extension CMFormatDescription {
    /// Dolby Vision profil 5 : pas d'image HDR10 dessous.
    var isDolbyVisionOnly: Bool {
        let atoms = CMFormatDescriptionGetExtension(self, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        guard let config = atoms?["dvcC"] as? Data, config.count > 2 else { return false }
        return config[config.startIndex + 2] >> 1 == 5
    }
}
