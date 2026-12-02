"""Small shims so one API build works across Yamtrack releases (0.25 - 0.26+)."""

import datetime
import inspect

from django.utils import timezone
from django.utils.dateparse import parse_date

from app import statistics as stats
from app.providers import services


def _accepts(func, name):
    try:
        return name in inspect.signature(func).parameters
    except (TypeError, ValueError):
        return False


def search(media_type, query, page, source, user):
    """Call services.search, passing newer keyword args only when supported."""
    kwargs = {}
    if _accepts(services.search, "show_adult_titles"):
        kwargs["show_adult_titles"] = getattr(user, "show_adult_titles", True)
    return services.search(media_type, query, page, source, **kwargs)


def watch_episode(season, episode_number, end_date, notes=""):
    """Season.watch gained a notes argument in 0.26."""
    if _accepts(season.watch, "notes"):
        return season.watch(episode_number, end_date, notes)
    return season.watch(episode_number, end_date)


def activity_date_range(request):
    """Parse start-date / end-date query params (defaults to the last year)."""
    today = timezone.localdate()
    start_raw = request.GET.get("start-date") or ""
    end_raw = request.GET.get("end-date") or ""
    if start_raw == "all" and end_raw == "all":
        return None, None
    start = parse_date(start_raw) or today.replace(year=today.year - 1)
    end = parse_date(end_raw) or today
    return (
        timezone.make_aware(datetime.datetime.combine(start, datetime.time.min)),
        timezone.make_aware(datetime.datetime.combine(end, datetime.time.max)),
    )


def consumption_stats(user_media, media_count):
    """get_consumption_stats only exists from 0.26."""
    func = getattr(stats, "get_consumption_stats", None)
    if func is None:
        return []
    try:
        return func(user_media, media_count)
    except Exception:  # noqa: BLE001 - stats are optional
        return []
