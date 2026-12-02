from django.contrib.auth.decorators import login_not_required
from django.http import JsonResponse
from django.urls import include, path
from django.views.decorators.http import require_http_methods

from . import API_VERSION


@login_not_required
@require_http_methods(["GET", "HEAD"])
def index(_request):
    """Friendly response for people opening the API address in a browser."""
    return JsonResponse(
        {
            "service": "yamtrack-api",
            "api_version": API_VERSION,
            "message": "Yamtrack Mobile API is running. Sign in from the Yamtrack iOS app.",
            "health": "/api/v1/ping",
        },
    )


def not_found(_request, exception=None):  # noqa: ARG001
    """JSON 404 (Yamtrack's HTML error pages need the full website)."""
    return JsonResponse({"error": "Not found", "code": "not_found"}, status=404)


def server_error(_request):
    """JSON 500."""
    return JsonResponse({"error": "Server error", "code": "server_error"}, status=500)


def bad_request(_request, exception=None):  # noqa: ARG001
    """JSON 400."""
    return JsonResponse({"error": "Bad request", "code": "bad_request"}, status=400)


def permission_denied(_request, exception=None):  # noqa: ARG001
    """JSON 403."""
    return JsonResponse({"error": "Forbidden", "code": "forbidden"}, status=403)


handler400 = bad_request
handler403 = permission_denied
handler404 = not_found
handler500 = server_error

urlpatterns = [
    path("", index),
    path("api/v1/", include("yamtrack_api.urls")),
]
