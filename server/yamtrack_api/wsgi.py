"""WSGI entry point for the API sidecar."""

import os

from django.core.wsgi import get_wsgi_application

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "yamtrack_api.settings")

application = get_wsgi_application()
