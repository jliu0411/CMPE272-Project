import unittest

from app.category_suggestion import (
    SUPPORTED_CATEGORIES,
    suggest_category,
)


class CategorySuggestionTests(unittest.TestCase):
    def test_suggests_meals_for_restaurant_expense(self):
        result = suggest_category(
            "Lunch with a customer at a restaurant"
        )

        self.assertEqual(result.category, "Meals")
        self.assertFalse(result.abstained)
        self.assertGreaterEqual(result.confidence, 0.7)

    def test_suggests_transportation_for_taxi_expense(self):
        result = suggest_category(
            "Taxi from airport to customer site"
        )

        self.assertEqual(
            result.category,
            "Transportation",
        )
        self.assertFalse(result.abstained)

    def test_abstains_for_ambiguous_description(self):
        result = suggest_category(
            "Buy office equipment for the team"
        )

        self.assertTrue(result.abstained)
        self.assertIsNone(result.category)
        self.assertTrue(result.candidates)

    def test_abstains_when_there_is_no_evidence(self):
        result = suggest_category(
            "Business expense"
        )

        self.assertTrue(result.abstained)
        self.assertIsNone(result.category)

    def test_never_returns_an_invalid_category(self):
        descriptions = [
            "hotel stay",
            "team lunch",
            "printer paper",
            "parking fee",
            "new laptop",
            "unknown expense",
        ]

        for description in descriptions:
            result = suggest_category(description)

            self.assertTrue(
                result.category is None
                or result.category in SUPPORTED_CATEGORIES
            )


if __name__ == "__main__":
    unittest.main()