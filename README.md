# REMS — Reimbursement & Expense Management System

** CMPE 272 Final Project · Team The Incredibles**

## 1. Project Overview

REMS gives employees one place to submit business expenses, attach receipts, and track reimbursement decisions. Managers review employee expenses, and administrators review manager submissions and oversee company spending. The project illustrates how an enterprise application can enforce reimbursement policies, protect financial records, and audit decisions across several user roles.

## 2. Features

**Employee**

- Sign in with email and password, submit expenses, and attach PDF, JPEG, or PNG receipts up to 5 MB.
- View pending, approved, and rejected expenses and request reconsideration of a rejection.

**Manager**

- Open the shared employee approval queue and inspect expense details, receipts, and review summaries.
- Approve expenses or reject them with a reason. Decide employee reconsideration requests.

**Administrator**

- Manage user roles and configure active reimbursement limits and receipt requirements by role and category.
- View company expense statistics and search, filter, and sort expense records. Inspect spending reports and audit history.
- Review manager submissions and reconsideration requests. Administrators can also review other users’ expenses.

Review access is based on roles. Users cannot decide their own expenses. A legacy admin API still supports individual reviewer assignments for older records.

## 3. Technology Stack

| Technology | Role in REMS |
| --- | --- |
| React + Vite | Web interface |
| Python + FastAPI | Validated API with OpenAPI documentation |
| Supabase PostgreSQL | Expense, policy, approval, and audit data with row-level security |
| Supabase Auth | Email/password sign-in and access tokens |
| Supabase Storage | Private receipt files |
| GitHub Actions | Runs tests, builds the frontend, checks API health, and validates Terraform. [Verified CI run](https://github.com/jliu0411/CMPE272-Project/actions/runs/46710946146) |
| Netlify | Deployed frontend. [Open REMS](https://rems-front.netlify.app/) |
| Render | Deployed FastAPI service. [API health endpoint](https://rems-api-xa86.onrender.com/health) |
| Terraform | Configures Netlify and Render. Both validation jobs passed. The apply job was skipped in the linked run. |

## 4. Project Structure

```text
CMPE272-Project/
├── backend/          FastAPI routes, expense rules, and Python tests
├── frontend/         React pages, components, and Vitest suites
├── supabase/         PostgreSQL migrations and SQL integration tests
├── infrastructure/  Terraform configuration for Netlify and Render
├── docs/            Architecture notes and test screenshot folder
├── .github/         GitHub Actions workflow
└── README.md
```

## 5. How to Run Locally

Use Git, Node.js 24 with npm, Python 3.12 (the CI version), and a Supabase project for development.

### Clone and install

```powershell
git clone https://github.com/jliu0411/CMPE272-Project.git
Set-Location CMPE272-Project
npm.cmd --prefix frontend ci
python -m venv backend/.venv
.\backend\.venv\Scripts\python.exe -m pip install -r backend/requirements.txt
```

### Configure environment files

Create `frontend/.env.local` with the project URL and publishable key.

```dotenv
VITE_SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co
VITE_SUPABASE_PUBLISHABLE_KEY=YOUR_SUPABASE_PUBLISHABLE_KEY
VITE_API_URL=http://localhost:8010
```

Copy [backend/.env.example](backend/.env.example) to `backend/.env` and set these values for the same Supabase project.

```dotenv
SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co
SUPABASE_SECRET_KEY=YOUR_SUPABASE_SECRET_KEY
FRONTEND_URL=http://localhost:5173
```

Keep the Supabase secret key in the backend environment. Never put it in a `VITE_*` variable or commit local environment files.

### Initialize Supabase

In the Supabase SQL Editor, apply the files in [supabase/migrations](supabase/migrations) in this order on a new development project.

1. `initial_schema.sql`
2. `add_expense_duplicate_check.sql`
3. `add_expense_review_flag_dismissals.sql`
4. The numbered migrations in ascending order, from `202611280001_admin_dashboard.sql` through `202611280007_role_based_expense_reviews.sql`

On a project with an existing schema, apply only pending migrations. The initial schema creates profiles, expenses, receipts, approvals, policies, audit logs, and the private `expense-receipts` bucket.

In Supabase **Authentication → Users**, create three test accounts and confirm their emails for local testing. The signup trigger creates an employee profile for each. In the development project’s table editor, set the `profiles.role` of two test accounts to `manager` and `admin`.

### Start both services

From the repository root, open a terminal for the backend.

```powershell
Set-Location backend
.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload --port 8010
```

From the repository root in a second terminal, start the frontend.

```powershell
npm.cmd --prefix frontend run dev -- --strictPort
```

Open the [local application](http://localhost:5173) or the [FastAPI documentation](http://localhost:8010/docs). To try the full workflow, submit an expense as an employee, review it as a manager, and check company spending as an administrator.

## 6. Testing and Results

Run from the repository root after installing dependencies. The local results below were verified on Windows with Python 3.14 and Node.js 24.

```powershell
Push-Location backend
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
Pop-Location
npm.cmd --prefix frontend test
npm.cmd --prefix frontend run build
npm.cmd --prefix frontend run lint
```

| Test category | Verified result |
| --- | --- |
| Backend tests | **68 passed.** Covers authentication, approval permissions, policy limits, receipt OCR, and review decisions. |
| Frontend tests | **25 passed** across 3 files. Covers expense submission, review workflows, and administrator screens. |
| Frontend build | **Passed.** Vite warned that the main JavaScript chunk exceeds 500 kB before compression. |
| Frontend lint | **Passed with 5 warnings.** Three concern `AuthContext` exports and effects, one concerns a render-time date calculation, and one concerns a mutable receipt-preview variable. |
| Integration tests | **3 SQL scripts passed** on disposable PostgreSQL 18.4 with minimal Supabase Auth and Storage stubs. They cover admin workflows, expense review requests, and spending reports. The FastAPI health and route smoke check also passed. Signed-in end-to-end tests against hosted Supabase were not run. |

The [backend tests](backend/tests), [frontend review workflow tests](frontend/src/pages/ExpenseReviewWorkflow.test.jsx), and [SQL integration scripts](supabase/tests) provide representative test cases. Run the SQL scripts as the database owner on a fresh test Supabase project with the migrations applied. Each script rolls back its fixtures.

## 7. Test Screenshots

- **TODO** — Add the backend test run at `docs/screenshots/backend-tests.png`.
- **TODO** — Add the frontend test run at `docs/screenshots/frontend-tests.png`.
- **TODO** — Add the GitHub Actions run at `docs/screenshots/github-actions.png` if available.

## 8. Additional Features

- **Policy validation and duplicate detection.** Expense submission checks active limits and receipt requirements and flags repeated date, amount, and currency combinations for the same user.
- **Receipt assistance.** The backend reads PDF text and uses local OCR for scans and photos, with an eight-page PDF limit. It suggests receipt fields and compares detected totals and currencies in the approval summary. Reviewers make the final decisions.
- **Audit and reporting.** Administrators can inspect expense events and view spending grouped by category, month, and currency.
- **Private receipts.** Supabase stores receipts in a private bucket. FastAPI checks the reviewer’s access before serving a file.

## 9. Future Improvements

- Add two-factor authentication for administrator accounts.
- Improve OCR for low-quality scans and varied receipt layouts.
- Send email notifications when an expense is submitted or decided.
- Add spending trends and budget comparisons to administrator reports.
