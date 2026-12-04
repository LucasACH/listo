import Foundation

/// An app run straight from the download (the disk image, the Downloads folder) is run by macOS
/// from a random read-only place, and stops working when the disk image is ejected. Listo offers
/// to put itself in Applications before it asks for any permission.
enum Relocation {
    /// Whether the app at `bundlePath` is somewhere it should not stay.
    static func shouldOffer(bundlePath: String, home: String) -> Bool {
        guard bundlePath.hasSuffix(".app") else { return false }
        if bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(home + "/Applications/") { return false }
        return bundlePath.contains("/AppTranslocation/") || bundlePath.hasPrefix("/Volumes/")
            || bundlePath.hasPrefix(home + "/Downloads/")
    }

    /// Where to put the app: Applications, or the user's own Applications when that one is not
    /// theirs to write (an account that is not an administrator).
    static func destination(home: String, isWritable: (String) -> Bool) -> String {
        isWritable("/Applications") ? "/Applications" : home + "/Applications"
    }

    /// Copies the app into `directory`, replacing a copy already there, and returns the new path.
    /// The copy is complete before the old one is touched, so a failure leaves things as they were.
    static func install(from bundlePath: String, into directory: String) throws -> String {
        let manager = FileManager.default
        let name = (bundlePath as NSString).lastPathComponent
        let target = directory + "/" + name
        let staging = directory + "/." + name + ".installing"
        try manager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? manager.removeItem(atPath: staging)
        try manager.copyItem(atPath: bundlePath, toPath: staging)
        // The download's quarantine mark would have macOS run the copy from a random place again.
        clearQuarantine(staging)
        if manager.fileExists(atPath: target) {
            _ = try manager.replaceItemAt(URL(fileURLWithPath: target), withItemAt: URL(fileURLWithPath: staging))
        } else {
            try manager.moveItem(atPath: staging, toPath: target)
        }
        return target
    }

    /// Whether the app at `bundlePath` is an older version than the one at `other`. False when
    /// either cannot be read, so a damaged copy in Applications is replaced.
    static func isOlder(_ bundlePath: String, than other: String) -> Bool {
        func version(_ path: String) -> String? {
            (NSDictionary(contentsOfFile: path + "/Contents/Info.plist")?["CFBundleVersion"] as? String)
        }
        guard let mine = version(bundlePath), let theirs = version(other) else { return false }
        return mine.compare(theirs, options: .numeric) == .orderedAscending
    }

    private static func clearQuarantine(_ path: String) {
        removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW)
        guard let files = FileManager.default.enumerator(atPath: path) else { return }
        for case let file as String in files {
            removexattr(path + "/" + file, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }
}
