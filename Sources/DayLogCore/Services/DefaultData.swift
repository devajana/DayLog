import Foundation
import GRDB

/// The categories and sub categories every new profile starts with.
///
/// Study subjects are deliberately not seeded: they are personal, so the user adds their own.
public enum DefaultData {
    public struct CategorySpec: Equatable {
        public let name: String
        public let color: String
        public let icon: String
        public let sortOrder: Int
        /// Activity sub categories, in display order.
        public let activities: [String]
    }

    /// The seeded study category's name; the "Add your first subject" prompt looks for it.
    public static let studyCategoryName = "Study"

    public static let categories: [CategorySpec] = [
        CategorySpec(
            name: studyCategoryName, color: "#3340C4", icon: "book.fill", sortOrder: 0,
            activities: ["Lecture", "Self-study", "Test"]
        ),
        CategorySpec(
            name: "Workout", color: "#E8742F", icon: "figure.run", sortOrder: 1,
            activities: ["Walk", "Run", "Strength training"]
        ),
    ]

    /// Inserts the defaults for `userId` inside the caller's transaction, so a profile and its
    /// defaults are created together or not at all.
    static func seed(userId: UUID, in db: Database, now: Int64) throws {
        for spec in categories {
            let category = Category(
                userId: userId, name: spec.name, color: spec.color, icon: spec.icon,
                sortOrder: spec.sortOrder, createdAt: now
            )
            try category.insert(db)
            for (index, name) in spec.activities.enumerated() {
                let activity = Subcategory(
                    userId: userId, categoryId: category.id, kind: .activity,
                    name: name, sortOrder: index, createdAt: now
                )
                try activity.insert(db)
            }
        }
    }
}
