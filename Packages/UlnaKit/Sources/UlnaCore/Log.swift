import os

/// Subsystem loggers. Errors are logged here and surfaced as UI state, never thrown at the user.
public enum Log {
    public static let subsystem = "dev.ulna.Ulna"
    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let editor = Logger(subsystem: subsystem, category: "editor")
    public static let files = Logger(subsystem: subsystem, category: "files")
    public static let lsp = Logger(subsystem: subsystem, category: "lsp")
    public static let host = Logger(subsystem: subsystem, category: "host")
    public static let process = Logger(subsystem: subsystem, category: "process")
}
