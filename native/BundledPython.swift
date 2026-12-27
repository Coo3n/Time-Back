import Foundation

/// The shipped app uses its own runtime, never a developer's Homebrew installation.
enum BundledPython {
    static func executable(in resources: URL) throws -> URL {
        let executable = resources.appendingPathComponent("python/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw NSError(domain: "TimeBack.Runtime", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Компонент Time Back повреждён. Установи приложение заново."])
        }
        return executable
    }

    static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("PYTHON") && !$0.key.hasPrefix("DYLD_")
        }
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return environment
    }
}
