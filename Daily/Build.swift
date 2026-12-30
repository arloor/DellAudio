import Foundation

// All four fields are covered by the installed bundle's signature.
enum Build {
    private static let info = Bundle.main.infoDictionary ?? [:]
    static let owner = (info["DellAudioOwner"] as? NSNumber)?.uint32Value ?? 0
    static let targetUID = info["DellAudioTargetUID"] as? String ?? ""
    static let targetName = info["DellAudioTargetName"] as? String ?? ""
    static let id = info["DellAudioLocalBuild"] as? String ?? ""
    static let version = info["DellAudioVersion"] as? String ?? "0.0.0+unknown"
    static let details = info["DellAudioBuildDetails"] as? String ?? version
}
