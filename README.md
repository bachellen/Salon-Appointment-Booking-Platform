# Salon Appointment Booking Platform

Fork of [Vaibhav-bankar-18/Salon-Appoinment-Booking-Platform](https://github.com/Vaibhav-bankar-18/Salon-Appoinment-Booking-Platform),
prepared to run on AWS (EC2 Auto Scaling + ALB + RDS PostgreSQL + S3/CloudFront). The infrastructure
lives in a separate Terraform repository; this repository holds the application and how it is installed.

A full-stack booking app with role-based access. Customers view open slots, book and cancel.
Staff publish their own slots and see appointments. Admins manage services and all bookings.

**Stack:** Django, Django REST Framework, JWT (SimpleJWT), PostgreSQL 17, React (Vite)

## Features
- JWT authentication with three roles: customer, staff, admin
- Customers: browse open slots by date and service, book a slot, cancel a booking, view history
- Staff: create and remove their own slots, view their appointments
- Admin: manage services, view and cancel any booking
- **Double-booking prevention** at two levels: row lock inside a transaction, plus a partial
  unique database constraint (one active booking per slot)
- **Overlapping slots prevented in the database:** an exclusion constraint
  (`btree_gist`, staff `=` and time range `&&`) rejects two overlapping slots for one staff member,
  even when two requests race past the application check. Adjacent slots (10:00-10:30, 10:30-11:00) are allowed.
- **Cancellation cutoff:** customers can cancel up to 2 hours before the appointment (`CANCEL_CUTOFF_HOURS`)
- Automated tests for booking, double booking, overlap constraint, cancellation, permissions and `/health`

## Changes in this fork (AWS readiness)
| Change | Why |
|---|---|
| Migration `0002`: `btree_gist` + exclusion constraint on slots | Overlap rule enforced by PostgreSQL, not only in code |
| `GET /health` returns 200 without touching the database | Shallow ALB health check; a DB outage must not make the ASG replace healthy servers |
| Settings from environment variables / Secrets Manager, `DEBUG` off by default | 12-factor; no secrets in code or on disk |
| `config/rds_secret_backend` | Reads the RDS-managed master password per new connection, so 7-day rotation does not break the app |
| Admin and static files under `/api/` | CloudFront sends `/api/*` to the ALB and everything else to S3 |
| React calls same-origin `/api` | One domain, no CORS in production |
| `migrate_locked` command | PostgreSQL advisory lock so two booting instances never migrate at the same time |
| `seed_demo` refuses public demo passwords when `DEBUG` is off | Use `SEED_PASSWORD` for an AWS demo |
| `backend/deploy/` | systemd + Gunicorn, Nginx, CloudWatch agent, logrotate, `install.sh` |
| `scripts/deploy-frontend.sh` | Build, sync to S3, invalidate CloudFront |
| gitleaks pre-commit hook | Blocks commits that contain secrets |

## Run locally
Needs Python 3.12+, Node 20+, Docker (for PostgreSQL 17; the overlap constraint needs PostgreSQL).
```bash
# Database (pick your own local password)
docker run -d --name salon-pg -e POSTGRES_USER=salon -e POSTGRES_PASSWORD=change-me \
  -e POSTGRES_DB=salon -p 5432:5432 postgres:17

# Backend
cd backend
cp .env.example .env              # then set the same password in DATABASE_URL
python -m venv venv && source venv/bin/activate   # Windows: venv\Scripts\activate
pip install -r requirements.txt
set -a; . ./.env; set +a          # load .env into the shell
python manage.py migrate
python manage.py seed_demo        # demo users, services, slots
python manage.py runserver        # http://localhost:8000
python manage.py test             # 10 tests

# Frontend (new terminal) - Vite forwards /api to Django
cd frontend
npm install
npm run dev                       # http://localhost:5173
```
Local demo logins (local only; refused when `DEBUG` is off): `admin / Admin@12345`,
`priya / Staff@12345` (staff), `demo / Demo@12345` (customer).

Secret scanning: `pip install pre-commit && pre-commit install` once per clone.

## Configuration
| Variable | Local | AWS |
|---|---|---|
| `DEBUG` | `1` | unset (off) |
| `SECRET_KEY` / `DJANGO_SECRET_ARN` | any value / - | - / Secrets Manager ARN (all instances share it; it signs JWTs) |
| `DATABASE_URL` | `postgres://...localhost...` | - |
| `DB_SECRET_ARN`, `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_SSLMODE` | - | RDS-managed secret ARN, endpoint, 5432, `salon`, `require` |
| `ALLOWED_HOSTS` | `localhost,127.0.0.1` | CloudFront domain, ALB DNS name |
| `FRONTEND_URL` | `http://localhost:5173` | `https://<distribution>.cloudfront.net` |
| `LOG_PREFIX` | - | CloudWatch log group prefix used by `install.sh` |

## How it runs on AWS
```
Browser --HTTPS--> CloudFront --+-- /api/*  --> ALB --> Nginx :80 --> Gunicorn 127.0.0.1:8000 --> RDS PostgreSQL
                                +-- other  --> S3 (React build, private, Origin Access Control)
```
On boot, the EC2 user data (Terraform repository) installs packages, writes `/etc/salon/salon.env`
(hosts and ARNs only, no secrets), clones this repository at a pinned commit and runs
[`backend/deploy/install.sh`](backend/deploy/install.sh). The instance role allows reading only the two
app secrets, Systems Manager (Session Manager, no SSH) and the CloudWatch agent.

Logs: `/var/log/salon/app.log` (Gunicorn + Django), Nginx access/error logs, all shipped to
CloudWatch Logs as `<LOG_PREFIX>/app`, `/nginx-access`, `/nginx-error`.

**Deploy a back-end change:** commit, set the new commit as `app_git_ref` in Terraform and apply; the
Auto Scaling group's instance refresh replaces instances one at a time behind the ALB.

**Deploy a front-end change:** `scripts/deploy-frontend.sh <site-bucket> <distribution-id>`.

## API
| Method | Endpoint | Who |
|---|---|---|
| GET | `/health` | load balancer (no auth, no database) |
| POST | `/api/auth/register/` | public (creates a customer) |
| POST | `/api/auth/login/`, `/api/auth/refresh/` | public |
| GET | `/api/auth/me/` | any user |
| GET | `/api/services/` | any user (admin: full CRUD) |
| GET | `/api/slots/?date=YYYY-MM-DD&service=ID` | any user (customers see open slots only) |
| POST, DELETE | `/api/slots/` | staff, admin (409 if it overlaps another slot) |
| GET, POST | `/api/bookings/` | GET: any user (scoped by role), POST: customer |
| POST | `/api/bookings/{id}/cancel/` | customer (own), admin |
| - | `/api/admin/` | Django admin |
