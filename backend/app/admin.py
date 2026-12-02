import logging
from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, ConfigDict, Field, model_validator

from .dependencies import current_user, execute_rpc, get_db

Role = Literal["employee", "manager", "admin"]
Category = Literal["Travel", "Meals", "Office Supplies", "Transportation", "Equipment", "Other"]
Status = Literal["pending", "approved", "rejected"]
Sort = Literal["date_desc", "date_asc", "amount_desc", "amount_asc"]
Amount = Annotated[Decimal, Field(ge=0, le=Decimal("9999999999.99"), max_digits=12, decimal_places=2)]
Search = Annotated[str, Query(max_length=200)]
Offset = Annotated[int, Query(ge=0, le=2147483647)]
PageSize = Annotated[int, Query(ge=1, le=100)]

router = APIRouter(prefix="/admin", tags=["Administration"])
logger = logging.getLogger(__name__)


class RoleChange(BaseModel):
    model_config = ConfigDict(extra="forbid")
    role: Role


class ManagerChange(BaseModel):
    model_config = ConfigDict(extra="forbid")
    manager_id: UUID | None


class PolicyCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")
    role: Role
    category: Category
    max_amount: Amount
    receipt_required: bool = True
    active: bool = True


class PolicyUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")
    role: Role | None = None
    category: Category | None = None
    max_amount: Amount | None = None
    receipt_required: bool | None = None
    active: bool | None = None

    @model_validator(mode="after")
    def validate_changes(self):
        if not self.model_fields_set or any(
            getattr(self, field) is None for field in self.model_fields_set
        ):
            raise ValueError("Provide at least one policy field. Policy values cannot be null.")
        return self


class AdminOperations:
    def __init__(self, user=Depends(current_user), database=Depends(get_db)):
        self.actor_id = str(user.id)
        self.database = database
        try:
            profiles = (
                database.table("profiles").select("role")
                .eq("id", self.actor_id).limit(1).execute().data
            )
        except Exception as exc:
            logger.exception("Unable to check administrator access")
            raise HTTPException(500, "Unable to verify administrator access.") from exc
        if not profiles or profiles[0]["role"] != "admin":
            raise HTTPException(403, "Administrator access is required.")

    def run(self, operation, failure_message, **params):
        return execute_rpc(
            self.database, f"rems_admin_{operation}",
            {"p_actor_id": self.actor_id, **params}, failure_message,
        )


Admin = Annotated[AdminOperations, Depends()]


@router.get("/dashboard")
def dashboard(admin: Admin):
    return admin.run("dashboard", "Unable to load company statistics.")


@router.get("/spending-report")
def spending_report(admin: Admin, start_date: date | None = None, end_date: date | None = None):
    if start_date and end_date and start_date > end_date:
        raise HTTPException(422, "Start date must be on or before end date.")
    return admin.run(
        "spending_report", "Unable to load the spending report.",
        p_start_date=start_date.isoformat() if start_date else None,
        p_end_date=end_date.isoformat() if end_date else None,
    )


@router.get("/users")
def list_users(
    admin: Admin, search: Search = "", role: Role | None = None,
    reviewers_only: bool = False, exclude_id: UUID | None = None,
    offset: Offset = 0, limit: PageSize = 25,
):
    return admin.run(
        "users", "Unable to load users.", p_search=search.strip(), p_role=role,
        p_reviewers_only=reviewers_only, p_exclude_id=str(exclude_id) if exclude_id else None,
        p_offset=offset, p_limit=limit,
    )


@router.patch("/users/{user_id}/role")
def change_role(user_id: UUID, change: RoleChange, admin: Admin):
    return admin.run("change_role", "Unable to save the role.", p_target_id=str(user_id), p_role=change.role)


@router.patch("/users/{user_id}/manager")
def change_manager(user_id: UUID, change: ManagerChange, admin: Admin):
    return admin.run(
        "change_manager", "Unable to save the manager assignment.",
        p_target_id=str(user_id), p_manager_id=str(change.manager_id) if change.manager_id else None,
    )


@router.get("/policies")
def list_policies(admin: Admin, offset: Offset = 0, limit: PageSize = 25):
    return admin.run("policies", "Unable to load policies.", p_offset=offset, p_limit=limit)


@router.post("/policies", status_code=201)
def create_policy(policy: PolicyCreate, admin: Admin):
    return admin.run(
        "save_policy", "Unable to create the policy.",
        p_policy_id=None, p_changes=policy.model_dump(mode="json"),
    )


@router.patch("/policies/{policy_id}")
def update_policy(policy_id: UUID, policy: PolicyUpdate, admin: Admin):
    return admin.run(
        "save_policy", "Unable to update the policy.",
        p_policy_id=str(policy_id), p_changes=policy.model_dump(mode="json", exclude_unset=True),
    )


@router.get("/expenses")
def list_expenses(
    admin: Admin, search: Search = "", status: Status | None = None,
    category: Annotated[str | None, Query(max_length=200)] = None,
    sort: Sort = "date_desc", offset: Offset = 0, limit: PageSize = 25,
):
    return admin.run(
        "expenses", "Unable to load company expenses.", p_search=search.strip(),
        p_status=status, p_category=category, p_sort=sort, p_offset=offset, p_limit=limit,
    )


@router.get("/expenses/{expense_id}/audit-history")
def expense_audit_history(expense_id: UUID, admin: Admin, offset: Offset = 0, limit: PageSize = 25):
    return admin.run(
        "expense_audit_history", "Unable to load expense audit history.",
        p_expense_id=str(expense_id), p_offset=offset, p_limit=limit,
    )


@router.get("/category-feedback-metrics")
def category_feedback_metrics(admin: Admin):
    return admin.run(
        "category_feedback_metrics",
        "Unable to load category feedback metrics.",
    )
