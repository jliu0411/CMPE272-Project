from fastapi.responses import Response
import logging
import os
from typing import Literal
import uuid
from datetime import date
from decimal import Decimal, InvalidOperation
from fastapi import Request
from .ai_monitoring import monitor_ai_request
from . import admin, policy_assistant, review_requests

from fastapi import (
    Depends,
    FastAPI,
    File,
    Form,
    HTTPException,
    UploadFile,
)
from fastapi.middleware.cors import CORSMiddleware
from postgrest.exceptions import APIError
from httpx import RequestError
from pydantic import BaseModel, Field

from . import admin, review_requests
from .dependencies import FRONTEND_URL, current_user, db, execute_rpc
from .ai import (
    CategorySuggestion,
    ReceiptExtraction,
)
from .receipt_extraction import (
    MAX_RECEIPT_SIZE,
    extract_text_from_bytes,
    parse_receipt_text,
)

from .category_suggestion import suggest_category
from .review_flags import (
    ReviewFlag,
    policy_conflict_flag,
    possible_duplicate_flag,
    unusual_amount_flag,
    receipt_match_key,
    possible_receipt_match_flag,
)

# --------------------------------------------------
# Configuration
# --------------------------------------------------

app = FastAPI(title="REMS API", version="0.1.0")
app.middleware("http")(monitor_ai_request)
logger = logging.getLogger(__name__)
app.include_router(admin.router)
app.include_router(review_requests.router)
app.include_router(policy_assistant.router)

app.add_middleware(
    CORSMiddleware,
    allow_origins=[FRONTEND_URL],
    allow_credentials=True,
    allow_methods=["GET", "POST", "PATCH"],
    allow_headers=["Authorization", "Content-Type"],
)

CATEGORIES = {
    "Travel",
    "Meals",
    "Office Supplies",
    "Transportation",
    "Equipment",
    "Other",
}

ALLOWED_TYPES = {
    "application/pdf": ".pdf",
    "image/jpeg": ".jpg",
    "image/png": ".png",
}


# --------------------------------------------------
# Receipt validation
# --------------------------------------------------

def validate_receipt(receipt: UploadFile):
    if receipt.content_type not in ALLOWED_TYPES:
        raise HTTPException(
            status_code=400,
            detail="Receipt must be PDF, JPG, or PNG",
        )

    # Read at most 5 MB + 1 byte.
    content = receipt.file.read(MAX_RECEIPT_SIZE + 1)

    if not content:
        raise HTTPException(
            status_code=400,
            detail="Receipt is empty",
        )

    if len(content) > MAX_RECEIPT_SIZE:
        raise HTTPException(
            status_code=400,
            detail="Receipt exceeds 5 MB",
        )

    # Check basic file signatures instead of trusting
    # only the browser-supplied Content-Type.
    if receipt.content_type == "application/pdf":
        valid = content.startswith(b"%PDF-")
    elif receipt.content_type == "image/jpeg":
        valid = content.startswith(b"\xff\xd8\xff")
    else:
        valid = content.startswith(b"\x89PNG\r\n\x1a\n")

    if not valid:
        raise HTTPException(
            status_code=400,
            detail="Receipt contents do not match its file type",
        )

    return content


# --------------------------------------------------
# Health check
# --------------------------------------------------

@app.get("/health")
def health():
    return {"status": "ok", "service": "REMS API"}


@app.post(
    "/ai/receipts/extract",
    response_model=ReceiptExtraction,
)
def extract_receipt_fields(
    request: Request,
    receipt: UploadFile = File(...),
    user=Depends(current_user),
):
    content = validate_receipt(receipt)

    try:
        text = extract_text_from_bytes(
            content,
            receipt.content_type,
        )
        return parse_receipt_text(text)

    except Exception:
        request.state.ai_fallback = True
        logger.warning(
            "Receipt extraction unavailable for content type %s",
            receipt.content_type,
        )

        return ReceiptExtraction(
            warnings=[
                "Receipt extraction is unavailable. "
                "Please enter the fields manually."
            ],
            requires_confirmation=True,
        )

class CategorySuggestionRequest(BaseModel):
    description: str = Field(
        min_length=1,
        max_length=1000,
    )
    merchant: str | None = Field(
        default=None,
        max_length=120,
    )


@app.post(
    "/ai/category-suggestion",
    response_model=CategorySuggestion,
)
def get_category_suggestion(
    request: CategorySuggestionRequest,
    user=Depends(current_user),
):
    if os.getenv("REMS_AI_ENABLED", "true").strip().lower() not in {"true", "1", "yes", "on"}:
        return CategorySuggestion(
            abstained=True,
            reason="AI suggestions are disabled. Choose a category manually.",
        )

    suggestion = suggest_category(
        description=request.description,
        merchant=request.merchant,
    )
    if suggestion.abstained or suggestion.category is None:
        return suggestion

    try:
        result = db.table("audit_logs").insert({
            "actor_id": str(user.id),
            "action": "ai_category_suggested",
            "details": {"category": suggestion.category},
        }).execute()
    except (APIError, RequestError):
        result = None

    if not result or not result.data or not result.data[0].get("id"):
        return CategorySuggestion(
            abstained=True,
            reason="Category suggestions are unavailable. Choose a category manually.",
        )

    suggestion.suggestion_id = str(result.data[0]["id"])
    return suggestion

# --------------------------------------------------
# Submit expense
# --------------------------------------------------

@app.post("/expenses", status_code=201)
def create_expense(
    amount: str = Form(...),
    currency: str = Form("USD"),
    category: str = Form(...),
    expense_date: date = Form(...),
    description: str = Form(...),
    receipt: UploadFile | None = File(None),
    user=Depends(current_user),
):
    # 1. Validate fields
    try:
        value = Decimal(amount)
    except (InvalidOperation, ValueError):
        raise HTTPException(400, "Invalid expense amount")

    if (
        not value.is_finite()
        or value <= 0
        or value > Decimal("9999999999.99")
        or value.as_tuple().exponent < -2
    ):
        raise HTTPException(
            400,
            "Amount must be positive with at most two decimal places",
        )

    if currency != "USD":
        raise HTTPException(400, "Only USD is currently supported")

    if category not in CATEGORIES:
        raise HTTPException(400, "Invalid expense category")

    if expense_date > date.today():
        raise HTTPException(400, "Expense date cannot be in the future")

    description = description.strip()

    if not description or len(description) > 1000:
        raise HTTPException(
            400,
            "Description must contain 1 to 1000 characters",
        )

    # Validate receipt before creating records.
    receipt_data = None

    if receipt is not None:
        receipt_data = validate_receipt(receipt)

    try:
        # 2. Load the authenticated employee's profile
        profile_result = (
            db.table("profiles")
            .select("id, role")
            .eq("id", str(user.id))
            .single()
            .execute()
        )

        profile = profile_result.data

        if not profile:
            raise HTTPException(404, "Employee profile not found")

        # Check the active reimbursement policy, if configured.
        policy_result = (
            db.table("policies")
            .select("max_amount, receipt_required")
            .eq("role", profile["role"])
            .ilike("category", category)
            .eq("active", True)
            .execute()
        )

        policies = policy_result.data or []

        if policies:
            policy = policies[0]

            max_amount = Decimal(str(policy["max_amount"]))

            if value > max_amount:
                raise HTTPException(
                    400,
                    f"The reimbursement limit for {category} is {currency} {max_amount:,.2f} per expense.",
                )

            if policy["receipt_required"] and receipt_data is None:
                raise HTTPException(
                    400,
                    f"Attach a receipt for {category} expenses.",
                )

    except HTTPException:
        raise
    except Exception:
        raise HTTPException(
            500,
            "Unable to validate employee or reimbursement policy",
        )

    matching_expenses = (
        db.table("expenses")
        .select("id")
        .eq("employee_id", str(user.id))
        .eq("expense_date", expense_date.isoformat())
        .eq("amount", str(value))
        .eq("currency", currency)
        .limit(1)
        .execute()
    )

    possible_duplicate = bool(matching_expenses.data)

    # 5. Save the expense
    try:
        expense_result = (
            db.table("expenses")
            .insert({
                "employee_id": str(user.id),
                "amount": str(value),
                "currency": currency,
                "category": category,
                "expense_date": expense_date.isoformat(),
                "description": description,
                "status": "pending",
                "possible_duplicate": possible_duplicate,
            })
            .execute()
        )

        if not expense_result.data:
            raise RuntimeError("Expense insert returned no record")

        expense = expense_result.data[0]
        expense_id = expense["id"]

    except Exception as exc:
        logger.exception("Expense lookup or insert failed")
        raise HTTPException(500, "Unable to save expense") from exc

    # 6. Upload receipt and save metadata, if provided
    if receipt_data is not None:
        extension = ALLOWED_TYPES[receipt.content_type]
        storage_path = (
            f"{user.id}/{expense_id}/{uuid.uuid4().hex}{extension}"
        )

        try:
            db.storage.from_("expense-receipts").upload(
                path=storage_path,
                file=receipt_data,
                file_options={
                    "content-type": receipt.content_type,
                    "upsert": "false",
                },
            )

            db.table("receipts").insert({
                "expense_id": expense_id,
                "storage_path": storage_path,
                "original_name": receipt.filename or "receipt",
                "content_type": receipt.content_type,
                "size_bytes": len(receipt_data),
            }).execute()

        except Exception:
            # Best-effort cleanup. A proper transaction-based
            # workflow should replace this for production.
            try:
                db.storage.from_("expense-receipts").remove(
                    [storage_path]
                )
                db.table("expenses").delete().eq(
                    "id", expense_id
                ).execute()
            except Exception:
                pass

            raise HTTPException(
                500,
                "Receipt upload failed; please check expense history "
                "before retrying",
            )

    # 7. Record the submission in the audit log
    try:
        db.table("audit_logs").insert({
            "expense_id": expense_id,
            "actor_id": str(user.id),
            "action": "expense_submitted",
            "details": {
                "category": category,
                "amount": str(value),
                "currency": currency,
            },
        }).execute()
    except Exception:
        # Log server-side in a production implementation.
        # Do not claim the expense failed after it was saved.
        pass

    return {
        "id": expense_id,
        "status": "pending",
        "amount": str(value),
        "currency": currency,
        "category": category,
        "message": "Expense submitted successfully",
    }



# --------------------------------------------------
# Submit expense approval
# --------------------------------------------------

@app.post("/approve")
def submit_decision_for_expense_approval(
    expense_id: uuid.UUID,
    decision: Literal["approved", "rejected"],
    reason: str | None = None,
    user=Depends(current_user),
):
    reason = (reason or "").strip() or None
    if decision == "rejected" and reason is None:
        raise HTTPException(422, "A rejection reason is required.")

    return execute_rpc(
        db, "rems_review_expense",
        {
            "p_reviewer_id": str(user.id), "p_expense_id": str(expense_id),
            "p_decision": decision, "p_reason": reason,
        },
        "Unable to save the expense decision.",
    )


@app.get("/receipts/{receipt_id}/view")
def view_receipt(receipt_id: uuid.UUID, user=Depends(current_user)):
    receipt = execute_rpc(
        db, "rems_reviewable_receipt",
        {"p_reviewer_id": str(user.id), "p_receipt_id": str(receipt_id)},
        "Unable to load the receipt.",
    )
    content = db.storage.from_("expense-receipts").download(
        receipt["storage_path"]
    )
    return Response(
        content=content,
        media_type=receipt["content_type"],
        headers={
            "Content-Disposition": "inline",
            "Cache-Control": "private, no-store",
            "X-Content-Type-Options": "nosniff",
        },
    )

def summarize_current_policy(expense)-> tuple[str, ReviewFlag | None]:
    from httpx import HTTPError
    from postgrest.exceptions import APIError

    try:
        profiles = (
            db.table("profiles")
            .select("role")
            .eq("id", expense["employee_id"])
            .limit(1)
            .execute()
            .data
        )
        if not profiles or not profiles[0].get("role"):
            return "The employee’s current role is unavailable.", None

        role = profiles[0]["role"]
        category = expense["category"]
        policies = (
            db.table("policies")
            .select("max_amount, receipt_required")
            .eq("role", role)
            .ilike("category", category)
            .eq("active", True)
            .execute()
            .data
        )
    except (APIError, HTTPError):
        return "The current reimbursement policy could not be loaded.", None

    if not policies:
        return f"No active {category} policy is configured for the {role} role.", None
    if len(policies) > 1:
        return f"Multiple active {category} policies match the {role} role. Review the policy settings.", None

    policy = policies[0]
    limit = Decimal(str(policy["max_amount"]))
    amount = Decimal(str(expense["amount"]))
    comparison = "within" if amount <= limit else "above"
    receipt_attached = bool(expense.get("receipts"))
    requirement = "required" if policy["receipt_required"] else "optional"
    attachment = "present" if receipt_attached else "missing"

    return (
        f"The submitted amount is {comparison} the {category} limit of "
        f"{expense['currency']} {limit:,.2f} per expense for the {role} role. "
        f"Receipt {requirement}. Attachment {attachment}.",
        policy_conflict_flag(
            amount=amount,
            limit=limit,
            currency=expense["currency"],
            receipt_required=policy["receipt_required"],
            receipt_attached=receipt_attached,
        ),
    )

def get_unusual_amount_flag(expense) -> ReviewFlag | None:
    try:
        history = (
            db.table("expenses")
            .select("amount")
            .eq("employee_id", expense["employee_id"])
            .eq("category", expense["category"])
            .eq("currency", expense["currency"])
            .eq("status", "approved")
            .lt("created_at", expense["created_at"])
            .order("created_at", desc=True)
            .order("id", desc=True)
            .limit(20)
            .execute()
            .data
        )
    except (APIError, RequestError):
        return None

    return unusual_amount_flag(
        amount=Decimal(str(expense["amount"])),
        currency=expense["currency"],
        approved_amounts=[Decimal(str(row["amount"])) for row in history or []],
    )

def get_reviewable_expense(expense_id: uuid.UUID, reviewer_id: str):
    return execute_rpc(
        db, "rems_reviewable_expense",
        {"p_reviewer_id": reviewer_id, "p_expense_id": str(expense_id)},
        "Unable to load the expense for review.",
    )


@app.post("/expenses/{expense_id}/review-flags/{flag_code}/dismiss", status_code=204)
def dismiss_review_flag(
    expense_id: uuid.UUID,
    flag_code: Literal[
        "possible_duplicate", "policy_conflict", "unusual_amount", "possible_receipt_match"
    ],
    user=Depends(current_user),
):
    reviewer_id = str(user.id)
    get_reviewable_expense(expense_id, reviewer_id)
    try:
        db.table("expense_review_flag_dismissals").upsert(
            {"expense_id": str(expense_id), "reviewer_id": reviewer_id, "flag_code": flag_code},
            on_conflict="expense_id,reviewer_id,flag_code",
            ignore_duplicates=True,
            returning="minimal",
        ).execute()
    except (APIError, RequestError) as exc:
        raise HTTPException(503, "Unable to save the flag dismissal.") from exc
    return Response(status_code=204)


def get_dismissed_flag_codes(expense_id: uuid.UUID, reviewer_id: str) -> set[str]:
    try:
        dismissals = (
            db.table("expense_review_flag_dismissals")
            .select("flag_code")
            .eq("expense_id", str(expense_id))
            .eq("reviewer_id", reviewer_id)
            .execute()
            .data
        )
    except (APIError, RequestError) as exc:
        raise HTTPException(503, "Unable to load flag dismissals.") from exc
    return {row["flag_code"] for row in dismissals or []}

@app.get("/expenses/{expense_id}/approval-summary")
def get_approval_summary(
    expense_id: uuid.UUID,
    response: Response,
    user=Depends(current_user),
):
    from .approval_summary import summarize_amount

    reviewer_id = str(user.id)
    expense = get_reviewable_expense(expense_id, reviewer_id)

    comparisons = []
    extractions = []
    for receipt in expense.get("receipts") or []:
        extraction = read_receipt_extraction(receipt)
        extractions.append(extraction)

        comparisons.append({
            "receipt_id": receipt["id"],
            "filename": receipt["original_name"],
            "amount_comparison": summarize_amount(
                expense["amount"], expense["currency"], extraction
            ),
            "warnings": extraction.warnings,
        })

    duplicate_flag = possible_duplicate_flag(expense["possible_duplicate"])
    current_policy, policy_flag = summarize_current_policy(expense)
    amount_flag = get_unusual_amount_flag(expense)
    receipt_flag = get_receipt_match_flag(expense, extractions)
    flags = [
        flag for flag in (duplicate_flag, policy_flag, amount_flag, receipt_flag)
        if flag is not None
    ]
    dismissed_codes = get_dismissed_flag_codes(expense_id, reviewer_id) if flags else set()
    response.headers["Cache-Control"] = "private, no-store"
    return {
        "expense_id": expense["id"],
        "category": expense["category"],
        "expense_date": expense["expense_date"],
        "submitted_amount": expense["amount"],
        "currency": expense["currency"],
	    "current_policy": current_policy,
        "review_flags": [flag for flag in flags if flag.code not in dismissed_codes],
        "receipts": comparisons,
        "warnings": [] if comparisons else ["No receipt attached."],
    }

def read_receipt_extraction(receipt) -> ReceiptExtraction:
    try:
        content = db.storage.from_("expense-receipts").download(receipt["storage_path"])
        text = extract_text_from_bytes(content, receipt["content_type"])
        return parse_receipt_text(text)
    except Exception as exc:
        logger.warning("Receipt extraction failed (%s)", type(exc).__name__)
        return ReceiptExtraction(
            warnings=["Receipt could not be read. Review the original."]
        )


def get_receipt_match_flag(expense, extractions) -> ReviewFlag | None:
    current_keys = {
        key for receipt in extractions if (key := receipt_match_key(receipt)) is not None
    }
    if not current_keys:
        return None

    try:
        candidates = (
            db.table("receipts")
            .select("storage_path, content_type, expenses!inner(id)")
            .eq("expenses.employee_id", expense["employee_id"])
            .lt("expenses.created_at", expense["created_at"])
            .order("uploaded_at", desc=True)
            .order("id", desc=True)
            .limit(5)
            .execute()
            .data
        )
    except (APIError, RequestError):
        return None

    for candidate in candidates or []:
        if receipt_match_key(read_receipt_extraction(candidate)) in current_keys:
            return possible_receipt_match_flag()
    return None


class CategoryFeedbackRequest(BaseModel):
    response: Literal["accepted", "dismissed"]


@app.post("/ai/category-suggestions/{suggestion_id}/feedback")
def record_category_feedback(
    suggestion_id: uuid.UUID,
    feedback: CategoryFeedbackRequest,
    user=Depends(current_user),
):
    return execute_rpc(
        db,
        "rems_category_feedback",
        {
            "p_actor_id": str(user.id),
            "p_suggestion_id": str(suggestion_id),
            "p_response": feedback.response,
        },
        "Unable to record suggestion feedback.",
    )
