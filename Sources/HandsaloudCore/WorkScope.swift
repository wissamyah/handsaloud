import Foundation

public enum WorkPlace: String, CaseIterable, Codable, Sendable {
    /// Uses the pointer and the keyboard in the front app, where you can watch.
    case front
    /// Stays inside one app and leaves the pointer and the front app to you.
    case background
}

/// Where a task may work. Fixed when it starts, and kept until it ends.
public struct WorkScope: Equatable, Sendable {
    public var place: WorkPlace
    /// The bundle identifier of the only app that may be seen or used, in private mode.
    public var onlyApp: String?

    public init(place: WorkPlace = .front, onlyApp: String? = nil) {
        self.place = place
        self.onlyApp = onlyApp
    }

    public init(_ configuration: Configuration, request: String = "") {
        let isBackground = configuration.workPlace == .background || Self.asksForBackground(request)
        self.init(place: isBackground ? .background : .front, onlyApp: configuration.privateApp.isEmpty ? nil : configuration.privateApp)
    }

    /// "Rename the files in the background" works without changing a setting.
    public static func asksForBackground(_ request: String) -> Bool {
        request.range(of: #"\b(in the background|while I (work|keep working|carry on)|without (taking|using|moving) my (mouse|pointer))\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Who asked for something. Only the person's own words carry their authority.
public enum RequestSource: Equatable, Sendable {
    case person
    /// Set up earlier, and running now without being asked.
    case schedule
    /// Another program on this Mac, by the name it gave itself.
    case tool(String)
}
