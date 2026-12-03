import os
import re
from datetime import date
from typing import Annotated
from uuid import UUID

import httpx
from fastapi import APIRouter, Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials
from pydantic import BaseModel, StringConstraints

from .dependencies import SUPABASE_URL, bearer, current_user

router = APIRouter(prefix="/policy-assistant", tags=["Policy assistant"])

RECEIPT_QUESTION = re.compile(
    r"(?:are receipts required|is a receipt required|do i need (?:a receipt|receipts)) "
    r"for (.+)"
)

RECEIPT_RULE = re.compile(
    r"(?:itemized )?(?:a receipt is|receipts are) "
    r"(?:required|not required|optional) for "
    r"(.+?)\.?",
    re.IGNORECASE,
)

RECEIPT_CATEGORIES = {
    "a meal": "meal",
    "meal": "meal",
    "meals": "meal",
    "travel": "travel",
    "equipment": "equipment",
    "office supplies": "office supplies",
    "transportation": "transportation",
}


def receipt_category(match: re.Match[str] | None) -> str | None:
    if match is None:
        return None
    category = match.group(1).lower().removesuffix(" reimbursements").removesuffix(" reimbursement")
    return RECEIPT_CATEGORIES.get(category)


class PolicySearchRequest(BaseModel):
    question: Annotated[
        str, StringConstraints(strip_whitespace=True, min_length=1, max_length=500)
    ]
    as_of: date | None = None


class PolicyPassage(BaseModel):
    passage_id: UUID
    title: str
    version: str
    source_reference: str
    section_heading: str
    excerpt: str


class PolicySearchResponse(BaseModel):
    passages: list[PolicyPassage]
    abstained: bool


class PolicyAnswerResponse(BaseModel):
    answer: str | None
    citations: list[PolicyPassage]
    abstained: bool


def retrieve_policy_passages(
    request: PolicySearchRequest, token: str
) -> list[dict]:
    publishable_key = os.getenv("SUPABASE_PUBLISHABLE_KEY")
    if not publishable_key:
        raise HTTPException(503, "Policy search is unavailable")

    params = {"p_query": request.question}
    if request.as_of is not None:
        params["p_as_of"] = request.as_of.isoformat()

    try:
        response = httpx.post(
            f"{SUPABASE_URL.rstrip('/')}/rest/v1/rpc/rems_search_policy_passages",
            headers={
                "apikey": publishable_key,
                "Authorization": f"Bearer {token}",
            },
            json=params,
            timeout=5.0,
        )
        response.raise_for_status()
    except httpx.HTTPError as exc:
        raise HTTPException(502, "Unable to search policy passages") from exc

    return response.json()


@router.post("/search", response_model=PolicySearchResponse)
def search_policy(
    request: PolicySearchRequest,
    credentials: HTTPAuthorizationCredentials = Depends(bearer),
    _user=Depends(current_user),
):
    passages = retrieve_policy_passages(request, credentials.credentials)
    return {"passages": passages, "abstained": not passages}


@router.post("/ask", response_model=PolicyAnswerResponse)
def ask_policy(
    request: PolicySearchRequest,
    credentials: HTTPAuthorizationCredentials = Depends(bearer),
    _user=Depends(current_user),
):
    question = " ".join(request.question.lower().rstrip("?.").split())
    category = receipt_category(RECEIPT_QUESTION.fullmatch(question))

    if category:
        search_request = request.model_copy(update={"question": f"{category} receipts"})
        passages = retrieve_policy_passages(search_request, credentials.credentials)

        if len(passages) == 1:
            passage = passages[0]
            excerpt = passage["excerpt"]
            if receipt_category(RECEIPT_RULE.fullmatch(" ".join(excerpt.split()))) == category:
                return {
                    "answer": excerpt,
                    "citations": [passage],
                    "abstained": False,
                }

    return {"answer": None, "citations": [], "abstained": True}
