import unittest
from unittest.mock import patch

from app.ai import (
    AISettings,
    LocalMockProvider,
    get_ai_provider,
)


class AIArchitectureTests(unittest.TestCase):
    def test_local_provider_is_used_by_default(self):
        with patch.dict(
            "os.environ",
            {"REMS_AI_PROVIDER": "local"},
            clear=False,
        ):
            provider = get_ai_provider()

        self.assertIsInstance(provider, LocalMockProvider)

    def test_local_provider_abstains(self):
        provider = LocalMockProvider()

        extraction = provider.extract_receipt("receipt text")
        suggestion = provider.suggest_category("team lunch")
        risk_flags = provider.flag_risk({"amount": "25.00"})

        self.assertTrue(extraction.requires_confirmation)
        self.assertTrue(extraction.warnings)
        self.assertTrue(suggestion.abstained)
        self.assertEqual(risk_flags, [])

    def test_unapproved_provider_fails_closed(self):
        with patch.dict(
            "os.environ",
            {"REMS_AI_PROVIDER": "unknown-provider"},
            clear=False,
        ):
            with self.assertRaises(RuntimeError):
                get_ai_provider()

    def test_ai_settings_use_safe_defaults(self):
        with patch.dict("os.environ", {}, clear=True):
            settings = AISettings.from_env()

        self.assertEqual(settings.provider, "local")
        self.assertEqual(settings.retention_seconds, 0)
        self.assertEqual(settings.monthly_budget_usd, 0)


if __name__ == "__main__":
    unittest.main()