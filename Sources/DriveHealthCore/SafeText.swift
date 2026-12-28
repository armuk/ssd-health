import Foundation

extension String {
    /// Text that came from a device, without anything invisible or unreasonably long. Hidden characters
    /// could make a name show as something else.
    func cleaned(limit: Int = 64) -> String {
        let visible = unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                false
            default: true
            }
        }
        return String(String(String.UnicodeScalarView(visible)).prefix(limit))
            .trimmingCharacters(in: .whitespaces)
    }

    /// For a file name, where these characters separate folders.
    public var fileNameSafe: String {
        cleaned().map { "/:\\".contains($0) ? "-" : String($0) }.joined()
    }
}
