import json
import logging
from time import perf_counter

from fastapi import Request

logger = logging.getLogger("uvicorn.error")

# Only these local operations have a verified zero external model cost.
OPERATIONS = {
    "extract_receipt_fields": "receipt_extraction",
    "get_category_suggestion": "category_suggestion",
    "get_approval_summary": "approval_summary",
}


async def monitor_ai_request(request: Request, call_next):
    started = perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    finally:
        route = request.scope.get("route")
        operation = OPERATIONS.get(getattr(route, "name", None))
        if operation:
            outcome = "success"
            if status >= 400:
                outcome = "error"
            elif getattr(request.state, "ai_fallback", False):
                outcome = "fallback"

            event = {
                "event": "ai_request",
                "operation": operation,
                "status": status,
                "outcome": outcome,
                "latency_ms": round((perf_counter() - started) * 1000, 2),
                "estimated_model_cost_usd": 0.0,
            }
            logger.info("%s", json.dumps(event))
