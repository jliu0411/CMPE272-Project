import logging
import os
from pathlib import Path

from dotenv import load_dotenv
from fastapi import Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from postgrest.exceptions import APIError
from supabase import create_client

load_dotenv(Path(__file__).resolve().parents[1] / ".env")

SUPABASE_URL = os.getenv("SUPABASE_URL")
SUPABASE_SECRET_KEY = os.getenv("SUPABASE_SECRET_KEY")
FRONTEND_URL = os.getenv("FRONTEND_URL", "http://localhost:5173")

if not SUPABASE_URL or not SUPABASE_SECRET_KEY:
    raise RuntimeError("Missing Supabase environment variables")

db = create_client(SUPABASE_URL, SUPABASE_SECRET_KEY)
publishable_key = os.getenv("SUPABASE_PUBLISHABLE_KEY")
auth_client = (
    create_client(SUPABASE_URL, publishable_key)
    if publishable_key
    else db
)
logger = logging.getLogger(__name__)
bearer = HTTPBearer()


def get_db():
    return db


def current_user(credentials: HTTPAuthorizationCredentials = Depends(bearer)):
    try:
        user = auth_client.auth.get_user(credentials.credentials).user
    except Exception as exc:
        logger.warning(
            "Supabase get_user failed: type=%s status=%s code=%s",
            type(exc).__name__,
            getattr(exc, "status", None),
            getattr(exc, "code", None),
        )
        raise HTTPException(401, "Invalid or expired authentication token") from exc

    if not user:
        raise HTTPException(401, "Invalid authentication token")
    return user


def execute_rpc(database, name, params, failure_message):
    try:
        result = database.rpc(name, params).execute().data
        if not isinstance(result, dict):
            raise ValueError("Expected a database response object")
        return result
    except APIError as exc:
        if exc.code in {"PT400", "PT403", "PT404", "PT409", "PT422"}:
            raise HTTPException(int(exc.code[2:]), exc.message) from exc
        logger.exception("Database operation %s failed", name)
        raise HTTPException(500, failure_message) from exc
    except Exception as exc:
        logger.exception("Database operation %s failed", name)
        raise HTTPException(500, failure_message) from exc
