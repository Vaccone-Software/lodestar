import Foundation

package extension NSRegularExpression {
    static func constant(_ pattern: String, options: Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("the constant pattern \(pattern) is not a regular expression: \(error)")
        }
    }
}
