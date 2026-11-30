# REMS AI Architecture and Privacy Boundaries

## Scope

AI features are assistive only. AI may extract receipt fields, suggest expense
categories, or flag requests for human review.

AI must never automatically approve or reject a reimbursement. Final decisions
remain with employees, managers, and administrators through the existing
workflow.

## Data Flow

1. React sends an authenticated request to FastAPI.
2. FastAPI validates the request and receipt file.
3. FastAPI calls a configured AI provider.
4. The provider returns structured values with confidence scores.
5. React displays the suggestions as editable fields.
6. The employee explicitly confirms or overrides the suggestions.
7. The normal reimbursement and manager approval workflow continues.

AI provider credentials and raw receipt processing remain on the backend.
React must never receive provider credentials.

## Privacy Boundaries

- Do not commit AI provider credentials to Git.
- Do not expose provider credentials through `VITE_*` variables.
- Do not log raw receipt images or receipt text.
- Send only the minimum data required for an AI operation.
- Do not retain AI preview data by default.
- Keep receipt storage private.
- Enforce existing authentication, role permissions, and Supabase RLS policies.

## Data Contracts

Receipt extraction responses must include:

- merchant
- expense date
- currency
- total amount
- suggested category
- confidence score
- uncertainty warnings

Category suggestions must return either a valid category or an explicit
abstention result.

Risk flags must include:

- flag code
- severity
- explanation
- whether human review is required

## Failure Handling

AI failures must not block normal reimbursement processing.

The system must fall back to manual entry when:

- the provider is unavailable
- the request times out
- the receipt is blurry
- required fields are missing
- the result is ambiguous
- the provider returns invalid data

The system must show uncertainty instead of inventing values.

## Cost and Monitoring

The backend should enforce:

- provider timeout
- receipt size limit
- request rate limit
- monthly cost budget

Monitoring may record provider name, latency, failure type, abstention rate, and
cost metadata. Monitoring must not record receipt content or secrets.

## Provider Configuration

The default provider should be local or mock for development and testing.
External providers must be explicitly configured on the backend and must use
server-side secrets.