import Foundation

/// Pages of the iPhone's own apps that Inky finds by itself. Apple's small model often names the wrong place, or none.
public enum KnownPlaces {
    public struct Place: Equatable, Sendable {
        public let app: String, path: [String]
    }

    /// The first pattern that the request contains decides. More specific ones come first.
    private static let places: [(String, Place)] = [
        (#"world\s*clock"#, Place(app: "Clock", path: ["World Clock"])),
        (#"stop\s*watch"#, Place(app: "Clock", path: ["Stopwatch"])),
        (#"timers?"#, Place(app: "Clock", path: ["Timers"])),
        (#"alarms?"#, Place(app: "Clock", path: ["Alarms"])),
        (#"software updates?|ios updates?|update (?:for|to) (?:my|the|this) (?:iphone|phone)"#, Place(app: "Settings", path: ["General", "Software Update"])),
        (#"(?:iphone |phone )?storage"#, Place(app: "Settings", path: ["General", "iPhone Storage"])),
        (#"keyboard settings?|keyboards"#, Place(app: "Settings", path: ["General", "Keyboard"])),
        (#"serial number|model (?:name|number)|about (?:this|my) (?:iphone|phone)"#, Place(app: "Settings", path: ["General", "About"])),
        (#"wi-?fi"#, Place(app: "Settings", path: ["Wi-Fi"])),
        (#"bluetooth|airpods|headphones"#, Place(app: "Settings", path: ["Bluetooth"])),
        (#"low power mode|battery (?:settings?|health|usage)"#, Place(app: "Settings", path: ["Battery"])),
        (#"cellular|mobile data"#, Place(app: "Settings", path: ["Cellular"])),
        (#"notifications? settings?"#, Place(app: "Settings", path: ["Notifications"])),
        (#"brightness|display settings?|dark mode"#, Place(app: "Settings", path: ["Display & Brightness"])),
        (#"ringtone|sound settings?|haptics"#, Place(app: "Settings", path: ["Sounds & Haptics"])),
        (#"general settings?"#, Place(app: "Settings", path: ["General"])),
        (#"weather|forecast|temperature|umbrella"#, Place(app: "Weather", path: [])),
    ]

    public static func find(_ request: String) -> Place? {
        places.first { request.range(of: #"\b(?:"# + $0.0 + #")\b"#, options: [.regularExpression, .caseInsensitive]) != nil }?.1
    }
}
