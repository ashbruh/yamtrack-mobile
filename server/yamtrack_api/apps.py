from django.apps import AppConfig


class YamtrackApiConfig(AppConfig):
    """App config for the mobile API."""

    name = "yamtrack_api"
    verbose_name = "Yamtrack Mobile API"
    default_auto_field = "django.db.models.BigAutoField"
