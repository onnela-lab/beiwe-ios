import Foundation

/// One row of a data stream. Only streams flagged `sanitize` (survey answers and timings) have their free text made
/// safe for the backend's naive split on the delimiter; every other stream is written as is.
public func csvLine(fields: [String], sanitize: Bool, delimiter: String) -> String {
    guard sanitize else { return fields.joined(separator: delimiter) }
    let sanitizedFields = fields.map { field in
        field.replacingOccurrences(of: ",", with: ";")
            .replacingOccurrences(of: "[\t\n\r]", with: " ", options: .regularExpression)
    }
    return sanitizedFields.joined(separator: delimiter)
}
