import Foundation

extension UserDefaults {
    /// Settings shared by every process in this project.
    ///
    /// `UserDefaults.standard` is keyed by bundle identifier, so the CLI and
    /// the menu-bar app would each keep their own copy and disagree the moment
    /// you used both. Everything here describes displays, not the process that
    /// happened to write it.
    public static let awesomeDisplayShared =
        UserDefaults(suiteName: "pro.awesomedisplay.shared") ?? .standard
}
