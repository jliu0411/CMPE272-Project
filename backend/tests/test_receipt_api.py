import os
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from fastapi.testclient import TestClient

with patch.dict(os.environ, {
    "SUPABASE_URL": "https://rems-test.example",
    "SUPABASE_SECRET_KEY": "sb_secret_test_placeholder",
}):
    from app import main

from app.ai import ReceiptExtraction, SuggestedField


class ReceiptAPITests(unittest.TestCase):
    def setUp(self):
        main.app.dependency_overrides[main.current_user] = (
            lambda: SimpleNamespace(id="employee")
        )
        self.client = TestClient(main.app)

    def tearDown(self):
        main.app.dependency_overrides.clear()

    def test_returns_structured_receipt_preview(self):
        extraction = ReceiptExtraction(
            merchant=SuggestedField(
                value="Acme Cafe",
                confidence=0.9,
                source="receipt",
            ),
            total=SuggestedField(
                value="24.50",
                confidence=0.9,
                source="receipt",
            ),
        )

        with patch.object(
            main,
            "extract_text_from_bytes",
            return_value="receipt text",
        ), patch.object(
            main,
            "parse_receipt_text",
            return_value=extraction,
        ):
            response = self.client.post(
                "/ai/receipts/extract",
                files={
                    "receipt": (
                        "receipt.pdf",
                        b"%PDF-1.4 test receipt",
                        "application/pdf",
                    )
                },
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.json()["merchant"]["value"],
            "Acme Cafe",
        )
        self.assertEqual(
            response.json()["total"]["value"],
            "24.50",
        )
        self.assertTrue(
            response.json()["requires_confirmation"]
        )

    def test_rejects_unsupported_receipt_type(self):
        response = self.client.post(
            "/ai/receipts/extract",
            files={
                "receipt": (
                    "receipt.txt",
                    b"not a receipt image",
                    "text/plain",
                )
            },
        )

        self.assertEqual(response.status_code, 400)


if __name__ == "__main__":
    unittest.main()