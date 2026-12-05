"""Django settings. 12-factor: everything environment-specific comes from environment
variables (set by systemd on EC2) or from AWS Secrets Manager. Nothing secret is in code.

Environment variables
  DEBUG                 "1" only for local development. Default: off.
  SECRET_KEY            Django signing key (also signs JWTs) - or DJANGO_SECRET_ARN on AWS.
  DJANGO_SECRET_ARN     Secrets Manager secret holding SECRET_KEY (plain string).
  ALLOWED_HOSTS         Comma-separated, e.g. "dxxxx.cloudfront.net,internal-alb-dns".
  DATABASE_URL          Local development: postgres://user:pass@host:5432/db
  DB_SECRET_ARN         On AWS instead of DATABASE_URL: the RDS-managed master secret.
  DB_HOST, DB_PORT, DB_NAME, DB_SSLMODE   Used together with DB_SECRET_ARN.
  FRONTEND_URL          Public origin, e.g. https://dxxxx.cloudfront.net (CSRF and CORS).
  TIME_ZONE             Default Asia/Kolkata (the original app's value).
"""
import os
from datetime import timedelta
from pathlib import Path

import dj_database_url
from django.core.exceptions import ImproperlyConfigured

from config.secrets import get_secret

BASE_DIR = Path(__file__).resolve().parent.parent


def env_list(name, default=""):
    return [v.strip() for v in os.environ.get(name, default).split(",") if v.strip()]


DEBUG = os.environ.get("DEBUG", "0") == "1"

if os.environ.get("SECRET_KEY"):
    SECRET_KEY = os.environ["SECRET_KEY"]
elif os.environ.get("DJANGO_SECRET_ARN"):
    SECRET_KEY = get_secret(os.environ["DJANGO_SECRET_ARN"])
elif DEBUG:
    SECRET_KEY = "dev-only-not-secret"
else:
    raise ImproperlyConfigured("Set SECRET_KEY or DJANGO_SECRET_ARN (or DEBUG=1 for local development).")

ALLOWED_HOSTS = env_list("ALLOWED_HOSTS", "localhost,127.0.0.1")

INSTALLED_APPS = [
    "django.contrib.admin", "django.contrib.auth", "django.contrib.contenttypes",
    "django.contrib.sessions", "django.contrib.messages", "django.contrib.staticfiles",
    "django.contrib.postgres",
    "rest_framework", "corsheaders",
    "accounts", "bookings",
]

MIDDLEWARE = [
    "config.health.HealthCheckMiddleware",  # first: answers /health before host validation
    "django.middleware.security.SecurityMiddleware",
    "whitenoise.middleware.WhiteNoiseMiddleware",
    "corsheaders.middleware.CorsMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]

ROOT_URLCONF = "config.urls"
WSGI_APPLICATION = "config.wsgi.application"

TEMPLATES = [{
    "BACKEND": "django.template.backends.django.DjangoTemplates",
    "DIRS": [], "APP_DIRS": True,
    "OPTIONS": {"context_processors": [
        "django.template.context_processors.request",
        "django.contrib.auth.context_processors.auth",
        "django.contrib.messages.context_processors.messages",
    ]},
}]

# Database: PostgreSQL only (the overlap exclusion constraint needs it).
if os.environ.get("DB_SECRET_ARN"):
    # On AWS: host/name from environment, username/password from the RDS-managed secret.
    DATABASES = {"default": {
        "ENGINE": "config.rds_secret_backend",
        "HOST": os.environ["DB_HOST"],
        "PORT": os.environ.get("DB_PORT", "5432"),
        "NAME": os.environ.get("DB_NAME", "salon"),
        "SECRET_ARN": os.environ["DB_SECRET_ARN"],
        "CONN_MAX_AGE": 600,
        "CONN_HEALTH_CHECKS": True,
        "OPTIONS": {"sslmode": os.environ.get("DB_SSLMODE", "require")},
    }}
elif os.environ.get("DATABASE_URL"):
    # Local development: the PostgreSQL 17 container described in the README.
    DATABASES = {"default": dj_database_url.config(conn_max_age=600)}
else:
    raise ImproperlyConfigured("Set DATABASE_URL (local) or DB_SECRET_ARN + DB_HOST (AWS).")

AUTH_USER_MODEL = "accounts.User"
AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation.MinimumLengthValidator"},
    {"NAME": "django.contrib.auth.password_validation.CommonPasswordValidator"},
]

TIME_ZONE = os.environ.get("TIME_ZONE", "Asia/Kolkata")
USE_TZ = True
# Under /api so CloudFront's "/api/*" behaviour routes admin static files to the ALB too.
STATIC_URL = "/api/static/"
STATIC_ROOT = BASE_DIR / "staticfiles"
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

# The browser talks to one origin (CloudFront), so CORS is only needed for local Vite dev.
# An empty value means "not set" (e.g. on AWS before the CloudFront domain exists): Django
# refuses to start if these lists contain an empty origin.
FRONTEND_URL = os.environ.get("FRONTEND_URL", "").strip() or ("http://localhost:5173" if DEBUG else "")
CORS_ALLOWED_ORIGINS = [FRONTEND_URL] if FRONTEND_URL else []
CSRF_TRUSTED_ORIGINS = [FRONTEND_URL] if FRONTEND_URL else []

if not DEBUG:
    # TLS ends at CloudFront, so no HTTPS redirect here (it would loop); cookies are still
    # marked Secure because the browser only ever sees the HTTPS CloudFront URL.
    SESSION_COOKIE_SECURE = True
    CSRF_COOKIE_SECURE = True

REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": ["rest_framework_simplejwt.authentication.JWTAuthentication"],
    "DEFAULT_PERMISSION_CLASSES": ["rest_framework.permissions.IsAuthenticated"],
}
SIMPLE_JWT = {"ACCESS_TOKEN_LIFETIME": timedelta(minutes=30), "REFRESH_TOKEN_LIFETIME": timedelta(days=7)}

# Logs go to stdout/stderr -> journald -> CloudWatch agent -> CloudWatch Logs.
LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {"plain": {"format": "%(asctime)s %(levelname)s %(name)s %(message)s"}},
    "handlers": {"console": {"class": "logging.StreamHandler", "formatter": "plain"}},
    "root": {"handlers": ["console"], "level": os.environ.get("LOG_LEVEL", "INFO")},
}

# Customers can cancel only up to this many hours before the appointment.
CANCEL_CUTOFF_HOURS = 2
