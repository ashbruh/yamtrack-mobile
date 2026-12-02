"""Settings for the API sidecar.

Imports Yamtrack's own settings unchanged, then only adds this app and swaps
the URL configuration, so the sidecar always behaves like the main server.
"""

import os

from config.settings import *  # noqa: F403
from config.settings import INSTALLED_APPS, MIDDLEWARE

INSTALLED_APPS = [
    *[a for a in INSTALLED_APPS if a != "debug_toolbar"],
    "yamtrack_api",
]
ROOT_URLCONF = "yamtrack_api.root_urls"

# The API sits on its own hostname behind your reverse proxy.
_hosts = os.environ.get("API_ALLOWED_HOSTS", "*")
ALLOWED_HOSTS = [h.strip() for h in _hosts.split(",") if h.strip()]

# The debug toolbar is never useful for JSON clients.
MIDDLEWARE = [m for m in MIDDLEWARE if "debug_toolbar" not in m]

# How long an app login stays valid (seconds). Default: 365 days.
API_TOKEN_MAX_AGE = int(os.environ.get("API_TOKEN_MAX_AGE", 60 * 60 * 24 * 365))
