import os
from datetime import date
from typing import Annotated
from uuid import UUID

import httpx
from fastapi import APIRouter, Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials
from pydantic import BaseModel, StringConstraints

from .dependencies import SUPABASE_URL, bearer, current_user

router = APIRouter(prefix="/policy-assistant", tags=["Policy assistant"])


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


@router.post("/search", response_model=PolicySearchResponse)
def search_policy(
    request: PolicySearchRequest,
    credentials: HTTPAuthorizationCredentials = Depends(bearer),
    _user=Depends(current_user),
):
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
                "Authorization": f"Bearer {credentials.credentials}",
            },
            json=params,
            timeout=5.0,
        )
        response.raise_for_status()
    except httpx.HTTPError as exc:
        raise HTTPException(502, "Unable to search policy passages") from exc

    passages = response.json()
    return {"passages": passages, "abstained": not passages}