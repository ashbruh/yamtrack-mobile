"""Request plumbing for the API: token auth, JSON parsing, error handling."""

import datetime
import decimal
import json
import logging
import uuid
from functools import wraps

import requests
from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.decorators import login_not_required
from django.core import signing
from django.core.cache import cache
from django.core.exceptions import ObjectDoesNotExist, ValidationError
from django.core.serializers.json import DjangoJSONEncoder
from django.db import models
from django.http import Http404, JsonResponse
from django.utils.crypto import constant_time_compare, salted_hmac
from django.utils.functional import Promise
from django.views.decorators.csrf import csrf_exempt

from app.providers.services import ProviderAPIError

logger = logging.getLogger(__name__)

TOKEN_SALT = "yamtrack_api.auth.v1"
LOGIN_FAILURE_LIMIT = 10
LOGIN_FAILURE_WINDOW = 15 * 60


class ApiError(Exception):
    """An error with an HTTP status that is returned to the client as JSON."""

    def __init__(self, message, status=400, code="bad_request"):
        """Store message, status and machine readable code."""
        super().__init__(message)
        self.message = message
        self.status = status
        self.code = code


class Encoder(DjangoJSONEncoder):
    """JSON encoder that copes with everything Yamtrack hands us."""

    def default(self, o):
        """Encode lazy strings, decimals, datetimes, sets and models."""
        if isinstance(o, Promise):
            return str(o)
        if isinstance(o, decimal.Decimal):
            return float(o)
        if isinstance(o, datetime.datetime):
            return o.isoformat()
        if isinstance(o, datetime.date):
            return o.isoformat()
        if isinstance(o, (set, frozenset, tuple)):
            return list(o)
        if isinstance(o, uuid.UUID):
            return str(o)
        if isinstance(o, models.Model):
            return str(o)
        try:
            return super().default(o)
        except TypeError:
            return str(o)


def json_response(payload, status=200):
    """Return a JSON response using the API encoder."""
    return JsonResponse(payload, status=status, encoder=Encoder, safe=False)


# --- Tokens -----------------------------------------------------------------


def _user_fingerprint(user):
    """Return a value that changes when the password or calendar token changes.

    Changing the password, or regenerating the token in Yamtrack's settings,
    therefore signs every app session out.
    """
    material = f"{user.get_session_auth_hash()}:{user.token}"
    return salted_hmac(TOKEN_SALT, material).hexdigest()[:24]


def make_token(user):
    """Create a signed, stateless API token for a user."""
    return signing.dumps(
        {"u": user.pk, "f": _user_fingerprint(user)},
        salt=TOKEN_SALT,
        compress=True,
    )


def user_from_token(token):
    """Return the user for a token, or None when invalid/expired/revoked."""
    try:
        data = signing.loads(
            token,
            salt=TOKEN_SALT,
            max_age=getattr(settings, "API_TOKEN_MAX_AGE", 60 * 60 * 24 * 365),
        )
    except signing.BadSignature:
        return None

    user = get_user_model().objects.filter(pk=data.get("u"), is_active=True).first()
    if user is None:
        return None
    if not constant_time_compare(data.get("f", ""), _user_fingerprint(user)):
        return None
    return user


def client_ip(request):
    """Best effort client IP, honoring common reverse proxy headers."""
    forwarded = request.META.get("HTTP_X_FORWARDED_FOR")
    if forwarded:
        return forwarded.split(",")[0].strip()
    return request.META.get("HTTP_X_REAL_IP") or request.META.get("REMOTE_ADDR", "")


def check_login_rate_limit(request):
    """Raise when an IP has too many recent failed logins."""
    key = f"yamtrack_api_login_fail_{client_ip(request)}"
    if (cache.get(key) or 0) >= LOGIN_FAILURE_LIMIT:
        msg = "Too many failed sign-in attempts. Try again in 15 minutes."
        raise ApiError(msg, status=429, code="rate_limited")


def record_login_failure(request):
    """Count a failed login for the requesting IP."""
    key = f"yamtrack_api_login_fail_{client_ip(request)}"
    try:
        cache.incr(key)
    except ValueError:
        cache.set(key, 1, LOGIN_FAILURE_WINDOW)


# --- View decorator ---------------------------------------------------------


def _parse_body(request):
    if not request.body:
        return {}
    content_type = request.META.get("CONTENT_TYPE", "")
    if "application/json" in content_type:
        try:
            data = json.loads(request.body)
        except json.JSONDecodeError as exc:
            msg = "Request body is not valid JSON."
            raise ApiError(msg) from exc
        if not isinstance(data, dict):
            msg = "Request body must be a JSON object."
            raise ApiError(msg)
        return data
    return request.POST.dict()


def api_view(methods=("GET",), *, auth=True):
    """Turn a function returning a dict into an authenticated JSON endpoint."""
    allowed = {m.upper() for m in methods}

    def decorator(func):
        @wraps(func)
        def wrapper(request, *args, **kwargs):
            if request.method == "OPTIONS":
                return json_response({}, status=204)
            if request.method not in allowed:
                return json_response(
                    {"error": "Method not allowed", "code": "method_not_allowed"},
                    status=405,
                )
            try:
                if auth:
                    header = request.headers.get("Authorization", "")
                    token = header[7:].strip() if header.startswith("Bearer ") else ""
                    user = user_from_token(token) if token else None
                    if user is None:
                        msg = "Your session has expired. Please sign in again."
                        raise ApiError(msg, status=401, code="unauthorized")
                    request.user = user
                request.data = _parse_body(request)
                result = func(request, *args, **kwargs)
            except ApiError as exc:
                return json_response(
                    {"error": exc.message, "code": exc.code},
                    status=exc.status,
                )
            except (Http404, ObjectDoesNotExist):
                return json_response(
                    {"error": "Not found", "code": "not_found"},
                    status=404,
                )
            except ProviderAPIError as exc:
                return json_response(
                    {"error": str(exc), "code": "provider_error"},
                    status=502,
                )
            except requests.exceptions.RequestException as exc:
                logger.exception("Upstream request failed")
                return json_response(
                    {"error": f"Upstream service error: {exc}", "code": "upstream"},
                    status=502,
                )
            except ValidationError as exc:
                return json_response(
                    {"error": "; ".join(exc.messages), "code": "invalid"},
                    status=400,
                )
            except (KeyError, ValueError, TypeError) as exc:
                logger.exception("Bad API request")
                return json_response(
                    {"error": f"Invalid request: {exc}", "code": "bad_request"},
                    status=400,
                )
            except Exception as exc:
                logger.exception("Unhandled API error")
                return json_response(
                    {"error": f"Server error: {exc}", "code": "server_error"},
                    status=500,
                )
            if isinstance(result, JsonResponse):
                return result
            return json_response(result if result is not None else {"ok": True})

        wrapper = csrf_exempt(wrapper)
        return login_not_required(wrapper)

    return decorator


def require(data, *keys):
    """Return required keys from a dict or raise a helpful 400."""
    missing = [k for k in keys if data.get(k) in (None, "")]
    if missing:
        msg = f"Missing required field(s): {', '.join(missing)}"
        raise ApiError(msg)
    return [data[k] for k in keys]


def opt_int(value):
    """Parse an optional int coming from JSON or a query string."""
    if value in (None, "", "null", "None"):
        return None
    return int(value)
