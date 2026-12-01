from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, ConfigDict, StringConstraints, model_validator

from .dependencies import current_user, execute_rpc, get_db

router = APIRouter(tags=["Expense reviews"])

ReviewReason = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=1000)]
DecisionNote = Annotated[str, StringConstraints(strip_whitespace=True, max_length=1000)]


class ReviewRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    reason: ReviewReason


class ReviewDecision(BaseModel):
    model_config = ConfigDict(extra="forbid")
    decision: Literal["approved", "denied"]
    reason: DecisionNote | None = None

    @model_validator(mode="after")
    def require_denial_reason(self):
        if self.decision == "denied" and not self.reason:
            raise ValueError("A denial reason is required.")
        return self


@router.get("/expenses")
def get_expenses(user=Depends(current_user), database=Depends(get_db)):
    return execute_rpc(
        database, "rems_employee_expense_history",
        {"p_actor_id": str(user.id)}, "Unable to retrieve expense history",
    )


@router.post("/expenses/{expense_id}/review-request", status_code=201)
def request_review(
    expense_id: UUID, request: ReviewRequest,
    user=Depends(current_user), database=Depends(get_db),
):
    return execute_rpc(
        database, "rems_request_expense_review",
        {"p_actor_id": str(user.id), "p_expense_id": str(expense_id), "p_reason": request.reason},
        "Unable to submit the review request.",
    )


@router.get("/review-requests")
def list_review_requests(
    offset: Annotated[int, Query(ge=0, le=2147483647)] = 0,
    limit: Annotated[int, Query(ge=1, le=100)] = 25,
    user=Depends(current_user), database=Depends(get_db),
):
    return execute_rpc(
        database, "rems_expense_review_queue",
        {"p_actor_id": str(user.id), "p_offset": offset, "p_limit": limit},
        "Unable to load review requests.",
    )


@router.patch("/review-requests/{expense_id}")
def decide_review(
    expense_id: UUID, review: ReviewDecision,
    user=Depends(current_user), database=Depends(get_db),
):
    return execute_rpc(
        database, "rems_decide_expense_review",
        {
            "p_reviewer_id": str(user.id), "p_expense_id": str(expense_id),
            "p_decision": review.decision, "p_reason": review.reason or None,
        },
        "Unable to save the review decision.",
    )
