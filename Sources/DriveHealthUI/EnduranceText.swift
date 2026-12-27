import DriveHealthCore
import Foundation

extension Endurance {
    var usedText: String {
        let share = usedFraction.formatted(.percent.precision(.fractionLength(1)))
        let rating = isPublishedRating ? "rated" : "estimated"
        return "\(share) of the \(rating) \(formatBytes(ratedBytes)) of writes used"
    }

    var paceText: String {
        guard let pace, pace.days >= 1 else {
            return "An estimate of the time left needs \(Int(Self.minimumDays)) days of history."
        }
        let days = Int(pace.days)
        let average = "\(formatBytes(pace.bytesPerDay)) a day on average over \(days) \(days == 1 ? "day" : "days")"
        if pace.days < Self.minimumDays {
            return "\(average). An estimate of the time left needs \(Int(Self.minimumDays)) days."
        }
        return average + "."
    }

    var timeLeftText: String? {
        guard let daysLeft else { return nil }
        let years = daysLeft / 365.25
        if years > 30 { return "More than 30 years" }
        if years >= 1 { return "About \(years.formatted(.number.precision(.fractionLength(years < 10 ? 1 : 0)))) years" }
        let months = Int(years * 12)
        return months >= 1 ? "About \(months) \(months == 1 ? "month" : "months")" : "Less than a month"
    }

    var explanation: String {
        (isPublishedRating
            ? "The rating is the maker's warranty limit, not the point where a drive stops working."
            : "Estimated from the drive's own wear reading, which is a whole percentage, so it is rough.")
    }
}
