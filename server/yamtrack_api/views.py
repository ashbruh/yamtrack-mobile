"""JSON endpoints for the Yamtrack iOS app.

Every endpoint delegates to Yamtrack's own models, managers, forms and
provider services so behavior (auto-completing seasons, status cascades,
calendar refreshes, history) is exactly what the web UI does.
"""

import datetime
import logging

from django.apps import apps
from django.conf import settings
from django.contrib.auth import authenticate, get_user_model
from django.core.cache import cache
from django.core.paginator import Paginator
from django.db.models import Count, F, Q
from django.utils import timezone
from django.utils.dateparse import parse_date, parse_datetime

from app import helpers, history_processor
from app import statistics as stats
from app.forms import get_form_class
from app.models import (
    BasicMedia,
    Episode,
    Item,
    MediaTypes,
    Season,
    Sources,
    Status,
    UserMessage,
)
from app.providers import manual, services, tmdb
from events import tasks as event_tasks
from events.models import Event
from lists.models import CustomList, CustomListItem
from users.models import HomeSortChoices, MediaSortChoices, MediaStatusChoices

from . import API_VERSION, compat
from .core import (
    ApiError,
    api_view,
    check_login_rate_limit,
    make_token,
    opt_int,
    record_login_failure,
    require,
)
from .serializers import (
    UNKNOWN_YEAR,
    enriched_list,
    episode_dict,
    event_dict,
    item_dict,
    media_dict,
    tracked_summary,
)

logger = logging.getLogger(__name__)

TRACKABLE_TYPES = set(MediaTypes.values) - {MediaTypes.EPISODE.value}


def _check_media_type(media_type, allowed=TRACKABLE_TYPES):
    if media_type not in allowed:
        msg = f"Unsupported media type: {media_type}"
        raise ApiError(msg)
    return media_type


def _check_source(source):
    if source not in Sources.values:
        msg = f"Unsupported source: {source}"
        raise ApiError(msg)
    return source


def _pending_messages(user):
    """Return and mark as shown the persistent messages Yamtrack created."""
    pending = list(UserMessage.objects.filter(user=user, shown_at__isnull=True))
    if pending:
        UserMessage.objects.filter(id__in=[m.id for m in pending]).update(
            shown_at=timezone.now(),
        )
    return [{"level": m.level, "message": m.message} for m in pending]


def _fetch_media(user, media_type, instance_id):
    media = BasicMedia.objects.get_media_prefetch(user, media_type, instance_id)
    BasicMedia.objects._annotate_next_event([media])  # noqa: SLF001
    return media


# --- Meta / auth --------------------------------------------------------------


@api_view(["GET"], auth=False)
def ping(request):
    """Unauthenticated health/version probe used by the login screen."""
    return {
        "ok": True,
        "service": "yamtrack-api",
        "api_version": API_VERSION,
        "yamtrack_version": getattr(settings, "VERSION", None),
        "server_time": timezone.now(),
    }


@api_view(["POST"], auth=False)
def login(request):
    """Exchange a username/password (or a Yamtrack user token) for an API token."""
    check_login_rate_limit(request)
    data = request.data
    user = None

    if data.get("token"):
        user = get_user_model().objects.filter(
            token=str(data["token"]).strip(),
            is_active=True,
        ).first()
    else:
        username, password = require(data, "username", "password")
        user = authenticate(request, username=username, password=password)

    if user is None or not user.is_active:
        record_login_failure(request)
        msg = "Incorrect username or password."
        raise ApiError(msg, status=401, code="invalid_credentials")

    return {"token": make_token(user), "user": _user_payload(user)}


def _user_payload(user):
    return {
        "id": user.id,
        "username": user.username,
        "enabled_media_types": user.get_enabled_media_types(),
        "active_media_types": user.get_active_media_types(),
        "watch_provider_region": getattr(user, "watch_provider_region", ""),
        "date_format": getattr(user, "date_format", None),
        "calendar_token": user.token,
        "track_time": settings.TRACK_TIME,
        "timezone": settings.TIME_ZONE,
    }


@api_view(["GET"])
def me(request):
    """Return the signed-in user and server capabilities."""
    payload = _user_payload(request.user)
    payload["api_version"] = API_VERSION
    payload["yamtrack_version"] = getattr(settings, "VERSION", None)
    payload["messages"] = _pending_messages(request.user)
    return payload


@api_view(["GET"])
def messages(request):
    """Return pending Yamtrack notices (e.g. 'Season 2 marked in progress')."""
    return {"messages": _pending_messages(request.user)}


# --- Home / library -----------------------------------------------------------


@api_view(["GET"])
def home(request):
    """In-progress and planned media, grouped by type, like Yamtrack's home."""
    sort_by = request.GET.get("sort", HomeSortChoices.UPCOMING.value)
    if sort_by not in HomeSortChoices.values:
        sort_by = HomeSortChoices.UPCOMING.value

    wanted = request.GET.get("media_types")
    wanted = set(wanted.split(",")) if wanted else None

    sections = []
    for status in (Status.IN_PROGRESS.value, Status.PLANNING.value):
        grouped = BasicMedia.objects.get_home_status(
            user=request.user,
            status=status,
            sort_by=sort_by,
            items_limit=None,
        )
        groups = []
        for media_type, payload in grouped.items():
            if wanted and media_type not in wanted:
                continue
            groups.append(
                {
                    "media_type": media_type,
                    "total": payload["total"],
                    "items": [media_dict(m, media_type) for m in payload["items"]],
                },
            )
        sections.append({"status": status, "groups": groups})

    return {
        "sort": sort_by,
        "sections": sections,
        "messages": _pending_messages(request.user),
    }


@api_view(["GET"])
def library(request, media_type):
    """Paginated media list for one media type with filters and sorting."""
    _check_media_type(media_type)
    status_filter = request.GET.get("status", MediaStatusChoices.ALL)
    if status_filter not in MediaStatusChoices.values:
        status_filter = MediaStatusChoices.ALL
    sort = request.GET.get("sort", MediaSortChoices.TITLE.value)
    if sort not in MediaSortChoices.values:
        sort = MediaSortChoices.TITLE.value
    page_size = min(int(request.GET.get("page_size", 40)), 100)

    queryset = BasicMedia.objects.get_media_list(
        user=request.user,
        media_type=media_type,
        status_filter=status_filter,
        sort_filter=sort,
        search=request.GET.get("search") or None,
    )
    paginator = Paginator(queryset, page_size)
    page = paginator.get_page(request.GET.get("page", 1))
    object_list = list(page.object_list)
    BasicMedia.objects.annotate_max_progress(object_list, media_type)

    return {
        "media_type": media_type,
        "status": status_filter,
        "sort": sort,
        "page": page.number,
        "total_pages": paginator.num_pages,
        "total": paginator.count,
        "has_next": page.has_next(),
        "results": [media_dict(m, media_type) for m in object_list],
    }


@api_view(["GET"])
def library_counts(request):
    """Number of entries per status for each enabled media type."""
    counts = {}
    for media_type in request.user.get_enabled_media_types():
        if media_type == MediaTypes.EPISODE.value:
            continue
        model = apps.get_model("app", media_type)
        rows = (
            model.objects.filter(user=request.user)
            .values("status")
            .order_by()
            .annotate(n=Count("item", distinct=True))
        )
        by_status = {row["status"]: row["n"] for row in rows}
        by_status["All"] = sum(by_status.values())
        counts[media_type] = by_status
    return {"counts": counts}


# --- Search -------------------------------------------------------------------


@api_view(["GET"])
def search(request):
    """Search a provider; results include the user's tracking state."""
    media_type = _check_media_type(request.GET.get("media_type", "tv"))
    query = request.GET.get("q", "").strip()
    if not query:
        return {"page": 1, "total_pages": 0, "total_results": 0, "results": []}
    page = int(request.GET.get("page", 1))
    from app import config  # noqa: PLC0415

    default_source = config.get_default_source_name(media_type).value
    source = _check_source(request.GET.get("source") or default_source)

    data = compat.search(media_type, query, page, source, request.user)
    results = data.get("results") or []
    if results:
        results = enriched_list(
            helpers.enrich_items_with_user_data(request, results, "search"),
        )
    return {
        "media_type": media_type,
        "source": source,
        "page": data.get("page", page),
        "total_pages": data.get("total_pages", 1),
        "total_results": data.get("total_results", len(results)),
        "results": results,
    }


@api_view(["GET"])
def sources(request):
    """Which providers can be searched for each media type."""
    from app import config  # noqa: PLC0415

    payload = {}
    for media_type in TRACKABLE_TYPES - {MediaTypes.SEASON.value}:
        try:
            payload[media_type] = {
                "default": config.get_default_source_name(media_type).value,
                "sources": [
                    {"value": s.value, "label": s.label}
                    for s in config.get_sources(media_type)
                ],
            }
        except (KeyError, AttributeError, TypeError):
            continue
    return payload


# --- Details ------------------------------------------------------------------


def _strip_metadata(metadata, user):
    data = dict(metadata)
    data["media_id"] = str(data.get("media_id"))
    providers = data.pop("providers", None)
    region = getattr(user, "watch_provider_region", "")
    if providers is not None and region:
        try:
            data["watch_providers"] = tmdb.filter_providers(providers, region) or []
        except (AttributeError, TypeError):
            data["watch_providers"] = []
    else:
        data["watch_providers"] = []
    data.pop("tvdb_id", None)
    return data


def _enrich_related(request, metadata):
    related = metadata.get("related") or {}
    out = {}
    for section, items in related.items():
        if not items:
            continue
        try:
            out[section] = enriched_list(
                helpers.enrich_items_with_user_data(request, items, section),
            )
        except Exception:  # noqa: BLE001 - related data is best effort
            logger.exception("Could not enrich related section %s", section)
            out[section] = [
                {**i, "media_id": str(i.get("media_id")), "tracked": None}
                for i in items
            ]
    return out


def _upcoming_events_for(media_type, media_id, source, limit=10):
    now = timezone.now() - datetime.timedelta(days=1)
    if media_type == MediaTypes.TV.value:
        qs = Event.objects.filter(
            item__media_id=media_id,
            item__source=source,
            item__media_type=MediaTypes.SEASON.value,
        )
    else:
        qs = Event.objects.filter(
            item__media_id=media_id,
            item__source=source,
            item__media_type=media_type,
        )
    qs = (
        qs.filter(datetime__gte=now, datetime__year__lt=UNKNOWN_YEAR)
        .select_related("item")
        .order_by("datetime")
    )
    return [event_dict(e) for e in qs[:limit]]


@api_view(["GET"])
def media_detail(request, source, media_type, media_id):
    """Full metadata plus every tracking entry the user has for it."""
    _check_source(source)
    _check_media_type(media_type)
    metadata = services.get_media_metadata(media_type, media_id, source)
    user_medias = list(
        BasicMedia.objects.filter_media_prefetch(
            request.user,
            media_id,
            media_type,
            source,
        ),
    )
    if user_medias:
        helpers.refresh_item_image_if_missing(
            user_medias[0].item,
            metadata.get("image"),
        )
        BasicMedia.objects._annotate_next_event(user_medias)  # noqa: SLF001

    data = _strip_metadata(metadata, request.user)
    data["related"] = _enrich_related(request, metadata)
    data["entries"] = [media_dict(m, media_type) for m in user_medias]
    data["upcoming"] = _upcoming_events_for(media_type, media_id, source)

    # Item id lets the app manage custom lists without another round trip.
    item = Item.objects.filter(
        media_id=media_id,
        source=source,
        media_type=media_type,
        season_number=None,
        episode_number=None,
    ).first()
    data["item_id"] = item.id if item else None
    return data


def _episode_air_datetimes(media_id, source, season_number):
    events = Event.objects.filter(
        item__media_id=media_id,
        item__source=source,
        item__media_type=MediaTypes.SEASON.value,
        item__season_number=season_number,
        content_number__isnull=False,
    )
    return {e.content_number: e for e in events}


@api_view(["GET"])
def season_detail(request, source, media_id, season_number):
    """Season metadata, each episode's watch history and exact air time."""
    _check_source(source)
    season_number = int(season_number)
    tv_with_seasons = services.get_media_metadata(
        "tv_with_seasons",
        media_id,
        source,
        [season_number],
    )
    season_metadata = dict(tv_with_seasons[f"season/{season_number}"])

    user_medias = list(
        BasicMedia.objects.filter_media_prefetch(
            request.user,
            media_id,
            MediaTypes.SEASON.value,
            source,
            season_number=season_number,
        ),
    )
    current = user_medias[0] if user_medias else None
    episodes_in_db = list(current.episodes.all()) if current else []
    if current is not None:
        helpers.refresh_item_image_if_missing(current.item, season_metadata.get("image"))
        BasicMedia.objects._annotate_next_event(user_medias)  # noqa: SLF001

    if source == Sources.MANUAL.value:
        episodes = manual.process_episodes(season_metadata, episodes_in_db)
    else:
        episodes = tmdb.process_episodes(season_metadata, episodes_in_db)

    air_times = _episode_air_datetimes(media_id, source, season_number)
    episode_payload = []
    for ep in episodes:
        event = air_times.get(ep["episode_number"])
        episode_payload.append(
            {
                "episode_number": ep["episode_number"],
                "season_number": ep.get("season_number", season_number),
                "title": ep.get("title"),
                "overview": ep.get("overview"),
                "image": ep.get("image"),
                "air_date": ep.get("air_date"),
                "air_datetime": event_dict(event, include_item=False)
                if event
                else None,
                "runtime": ep.get("runtime"),
                "runtime_minutes": ep.get("runtime_minutes"),
                "history": [episode_dict(h) for h in ep.get("history", [])],
            },
        )

    season_metadata.pop("episodes", None)
    data = _strip_metadata(season_metadata, request.user)
    data["tv_title"] = tv_with_seasons.get("title")
    data["tv_image"] = tv_with_seasons.get("image")
    data["season_count"] = (tv_with_seasons.get("details") or {}).get("seasons")
    data["related"] = _enrich_related(request, season_metadata)
    data["episodes"] = episode_payload
    data["entries"] = [
        media_dict(m, MediaTypes.SEASON.value) for m in user_medias
    ]
    return data


# --- Tracking -----------------------------------------------------------------


def _form_value(value):
    if value is None:
        return ""
    if isinstance(value, bool):
        return "on" if value else ""
    if isinstance(value, (datetime.datetime, datetime.date)):
        return value.isoformat()
    return str(value)


def _normalize_date_input(value):
    """Accept ISO date or datetime strings from the app."""
    if value in (None, ""):
        return ""
    value = str(value)
    dt = parse_datetime(value)
    if dt is not None:
        if timezone.is_aware(dt):
            dt = timezone.localtime(dt)
        return dt.strftime("%Y-%m-%d %H:%M:%S")
    d = parse_date(value)
    if d is not None:
        return d.isoformat()
    msg = f"Invalid date: {value}"
    raise ApiError(msg)


@api_view(["POST"])
def media_save(request):
    """Create or update a tracking entry (partial updates are supported)."""
    data = request.data
    media_type, source, media_id = require(data, "media_type", "source", "media_id")
    _check_media_type(media_type)
    _check_source(source)
    media_id = str(media_id)
    season_number = opt_int(data.get("season_number"))
    instance_id = opt_int(data.get("instance_id"))

    if media_type == MediaTypes.SEASON.value and season_number is None:
        msg = "season_number is required for seasons"
        raise ApiError(msg)

    instance = None
    if instance_id:
        instance = BasicMedia.objects.get_media(request.user, media_type, instance_id)
    elif not data.get("new_entry"):
        # Default to updating the latest existing entry instead of duplicating.
        instance = (
            BasicMedia.objects.filter_media(
                request.user,
                media_id,
                media_type,
                source,
                season_number=season_number,
            )
            .order_by("-created_at")
            .first()
        )

    if instance is None:
        metadata = services.get_media_metadata(
            media_type,
            media_id,
            source,
            [season_number],
        )
        item, _created = Item.objects.get_or_create(
            media_id=media_id,
            source=source,
            media_type=media_type,
            season_number=season_number,
            defaults={"title": metadata["title"], "image": metadata["image"]},
        )
        model = apps.get_model(app_label="app", model_name=media_type)
        instance = model(item=item, user=request.user)
        is_new = True
    else:
        is_new = False

    form_class = get_form_class(media_type)
    fields = list(form_class.Meta.fields)
    form_data = {
        "media_type": media_type,
        "source": source,
        "media_id": media_id,
        "instance_id": instance.id or "",
    }
    if media_type == MediaTypes.SEASON.value:
        form_data["season_number"] = season_number

    for field in fields:
        if field in data:
            value = data[field]
            if field in ("start_date", "end_date"):
                value = _normalize_date_input(value)
            elif field == "progress" and media_type == MediaTypes.GAME.value:
                value = f"{int(value or 0)}min" if value not in (None, "") else ""
            form_data[field] = _form_value(value)
        elif not is_new:
            current = getattr(instance, field)
            if field in ("start_date", "end_date") and current is not None:
                current = timezone.localtime(current).strftime("%Y-%m-%d %H:%M:%S")
            elif field == "progress" and media_type == MediaTypes.GAME.value:
                current = f"{current}min"
            form_data[field] = _form_value(current)
        elif field == "status":
            form_data[field] = Status.COMPLETED.value
        elif field == "progress":
            form_data[field] = "0"

    form = form_class(form_data, instance=instance)
    if not form.is_valid():
        errors = []
        for field, field_errors in form.errors.items():
            errors.extend(f"{field}: {e}" for e in field_errors)
        raise ApiError("; ".join(errors) or "Invalid data", code="invalid")
    form.save()

    media = _fetch_media(request.user, media_type, form.instance.id)
    return {
        "entry": media_dict(media, media_type, include_children=True),
        "created": is_new,
        "messages": _pending_messages(request.user),
    }


@api_view(["POST"])
def media_delete(request):
    """Delete a tracking entry."""
    media_type, instance_id = require(request.data, "media_type", "instance_id")
    _check_media_type(media_type)
    media = BasicMedia.objects.get_media(request.user, media_type, int(instance_id))
    media.delete()
    return {"ok": True, "messages": _pending_messages(request.user)}


@api_view(["POST"])
def media_progress(request):
    """Increase or decrease progress by one step (one episode for seasons)."""
    media_type, instance_id, operation = require(
        request.data,
        "media_type",
        "instance_id",
        "operation",
    )
    _check_media_type(media_type)
    media = BasicMedia.objects.get_media_prefetch(
        request.user,
        media_type,
        int(instance_id),
    )
    if operation == "increase":
        media.increase_progress()
    elif operation == "decrease":
        media.decrease_progress()
    else:
        msg = "operation must be 'increase' or 'decrease'"
        raise ApiError(msg)

    media = _fetch_media(request.user, media_type, media.id)
    return {
        "entry": media_dict(media, media_type, include_children=True),
        "messages": _pending_messages(request.user),
    }


def _get_or_create_season(user, media_id, source, season_number):
    try:
        return Season.objects.get(
            item__media_id=media_id,
            item__source=source,
            item__season_number=season_number,
            item__episode_number=None,
            user=user,
        )
    except Season.DoesNotExist:
        tv_with_seasons = services.get_media_metadata(
            "tv_with_seasons",
            media_id,
            source,
            [season_number],
        )
        season_metadata = tv_with_seasons[f"season/{season_number}"]
        item, _created = Item.objects.get_or_create(
            media_id=media_id,
            source=source,
            media_type=MediaTypes.SEASON.value,
            season_number=season_number,
            defaults={
                "title": tv_with_seasons["title"],
                "image": season_metadata["image"],
            },
        )
        return Season.objects.create(
            item=item,
            user=user,
            score=None,
            status=Status.IN_PROGRESS.value,
            notes="",
        )


def _watch_date(value):
    if value in (None, ""):
        return timezone.now().replace(second=0, microsecond=0)
    dt = parse_datetime(str(value))
    if dt is None:
        d = parse_date(str(value))
        if d is None:
            msg = f"Invalid date: {value}"
            raise ApiError(msg)
        dt = datetime.datetime.combine(d, datetime.time(12, 0))
    if timezone.is_naive(dt):
        dt = timezone.make_aware(dt)
    return dt


def _season_response(user, season):
    media = _fetch_media(user, MediaTypes.SEASON.value, season.id)
    return {
        "entry": media_dict(media, MediaTypes.SEASON.value, include_children=True),
        "messages": _pending_messages(user),
    }


@api_view(["POST"])
def episode_watch(request):
    """Mark one episode (or every episode up to it) as watched."""
    data = request.data
    media_id, source = require(data, "media_id", "source")
    season_number = int(require(data, "season_number")[0])
    episode_number = int(require(data, "episode_number")[0])
    _check_source(source)
    media_id = str(media_id)
    watched_at = _watch_date(data.get("end_date"))
    notes = data.get("notes", "") or ""

    season = _get_or_create_season(request.user, media_id, source, season_number)

    if data.get("up_to"):
        watched = set(
            Episode.objects.filter(related_season=season).values_list(
                "item__episode_number",
                flat=True,
            ),
        )
        season_metadata = services.get_media_metadata(
            MediaTypes.SEASON.value,
            media_id,
            source,
            [season_number],
        )
        today = timezone.localdate()
        numbers = [
            ep["episode_number"]
            for ep in season_metadata.get("episodes", [])
            if ep["episode_number"] <= episode_number
            and ep["episode_number"] not in watched
            and (
                ep["episode_number"] == episode_number
                or helpers.is_released_date(ep.get("air_date"), today)
            )
        ]
        for number in sorted(numbers):
            season.refresh_from_db()
            compat.watch_episode(season, number, watched_at)
    else:
        compat.watch_episode(season, episode_number, watched_at, notes)

    season.refresh_from_db()
    return _season_response(request.user, season)


@api_view(["POST"])
def episode_unwatch(request):
    """Remove the latest watch of an episode."""
    data = request.data
    media_id, source = require(data, "media_id", "source")
    season_number = int(require(data, "season_number")[0])
    episode_number = int(require(data, "episode_number")[0])
    season = Season.objects.get(
        item__media_id=str(media_id),
        item__source=source,
        item__season_number=season_number,
        user=request.user,
    )
    season.unwatch(episode_number)
    season.refresh_from_db()
    return _season_response(request.user, season)


@api_view(["POST"])
def episode_delete_watch(request):
    """Delete one specific watch record of an episode."""
    episode_id = int(require(request.data, "episode_id")[0])
    episode = Episode.objects.select_related("related_season").get(
        id=episode_id,
        related_season__user=request.user,
    )
    season = episode.related_season
    episode.delete()
    season.refresh_from_db()
    return _season_response(request.user, season)


@api_view(["POST"])
def sync_metadata(request):
    """Drop cached provider data and refetch it (like Yamtrack's sync button)."""
    data = request.data
    media_type, source, media_id = require(data, "media_type", "source", "media_id")
    _check_media_type(media_type)
    _check_source(source)
    if source == Sources.MANUAL.value:
        msg = "Manual items cannot be synced."
        raise ApiError(msg)
    season_number = opt_int(data.get("season_number"))
    cache_key = f"{source}_{media_type}_{media_id}"
    if media_type == MediaTypes.SEASON.value:
        cache_key += f"_{season_number}"
    cache.delete(cache_key)
    metadata = services.get_media_metadata(
        media_type,
        media_id,
        source,
        [season_number],
    )
    item, _created = Item.objects.update_or_create(
        media_id=str(media_id),
        source=source,
        media_type=media_type,
        season_number=season_number,
        defaults={"title": metadata["title"], "image": metadata["image"]},
    )
    item.fetch_releases(delay=True)
    return {"ok": True}


# --- History ------------------------------------------------------------------


@api_view(["GET"])
def history(request, source, media_type, media_id):
    """Tracking history timeline for an item (optionally a season/episode)."""
    _check_source(source)
    season_number = opt_int(request.GET.get("season_number"))
    episode_number = opt_int(request.GET.get("episode_number"))
    user_medias = BasicMedia.objects.filter_media(
        request.user,
        media_id,
        media_type,
        source,
        season_number=season_number,
        episode_number=episode_number,
    )
    total = user_medias.count()
    timeline = []
    for index, media in enumerate(user_medias, start=1):
        records = media.history.all()
        if records:
            timeline.extend(
                history_processor.process_history_entries(
                    records,
                    media_type,
                    total - index + 1,
                    request.user,
                ),
            )
    entries = [
        {
            "id": entry["id"],
            "date": entry["date"],
            "entry_number": entry.get("media_entry_number"),
            "changes": [
                {"field": c.get("field"), "description": c.get("description")}
                for c in entry["changes"]
            ],
        }
        for entry in timeline
    ]
    entries.sort(key=lambda e: e["date"], reverse=True)
    return {"total_entries": total, "history": entries}


@api_view(["POST"])
def history_delete(request):
    """Delete one history record."""
    media_type, history_id = require(request.data, "media_type", "history_id")
    _check_media_type(media_type, set(MediaTypes.values))
    model = apps.get_model("app", f"historical{media_type.lower()}")
    model.objects.get(history_id=int(history_id), history_user=request.user).delete()
    return {"ok": True}


# --- Calendar / releases --------------------------------------------------------


@api_view(["GET"])
def calendar(request):
    """Releases for the user's active media between two dates (inclusive)."""
    today = timezone.localdate()
    start = parse_date(request.GET.get("start", "")) or today - datetime.timedelta(
        days=7,
    )
    end = parse_date(request.GET.get("end", "")) or today + datetime.timedelta(days=30)
    if (end - start).days > 400:  # noqa: PLR2004
        msg = "Date range too large (max 400 days)."
        raise ApiError(msg)

    events = Event.objects.get_user_events(request.user, start, end)
    tracking = _tracking_lookup(request.user, events)
    payload = []
    for event in events:
        data = event_dict(event)
        data["tracking"] = tracking.get(_tracking_key(event.item))
        payload.append(data)
    return {"start": start, "end": end, "events": payload}


def _tracking_key(item):
    if item.media_type == MediaTypes.SEASON.value:
        return (MediaTypes.TV.value, item.media_id, item.source)
    return (item.media_type, item.media_id, item.source)


def _tracking_lookup(user, events):
    """Map (media_type, media_id, source) -> status for the events' parents."""
    wanted = {}
    for event in events:
        media_type, media_id, source = _tracking_key(event.item)
        wanted.setdefault(media_type, set()).add((media_id, source))

    lookup = {}
    for media_type, keys in wanted.items():
        model = apps.get_model("app", media_type)
        query = Q()
        for media_id, source in keys:
            query |= Q(item__media_id=media_id, item__source=source)
        for media in (
            model.objects.filter(query, user=user)
            .select_related("item")
            .order_by("-created_at")
        ):
            key = (media_type, media.item.media_id, media.item.source)
            lookup.setdefault(key, {"status": media.status, "id": media.id})
    return lookup


@api_view(["POST"])
def calendar_reload(request):
    """Queue Yamtrack's 'refresh upcoming releases' task for this user."""
    event_tasks.reload_calendar.delay(request.user)
    return {"ok": True, "message": "Release refresh queued."}


# --- Lists --------------------------------------------------------------------


def _list_dict(custom_list, user, item_count=None):
    items = list(custom_list.items.all()[:4]) if item_count is None else []
    return {
        "id": custom_list.id,
        "name": custom_list.name,
        "description": custom_list.description,
        "owner": custom_list.owner.username,
        "is_owner": custom_list.owner_id == user.id,
        "collaborators": [c.username for c in custom_list.collaborators.all()],
        "item_count": item_count
        if item_count is not None
        else custom_list.items.count(),
        "images": [i.image for i in items],
        "updated_at": CustomListItem.objects.get_last_added_date(custom_list),
    }


@api_view(["GET", "POST"])
def lists(request):
    """List the user's custom lists, or create one."""
    if request.method == "POST":
        (name,) = require(request.data, "name")
        custom_list = CustomList.objects.create(
            name=str(name).strip()[:255],
            description=str(request.data.get("description", "")),
            owner=request.user,
        )
        return {"list": _list_dict(custom_list, request.user)}

    return {
        "lists": [
            _list_dict(cl, request.user)
            for cl in CustomList.objects.get_user_lists(request.user)
        ],
    }


def _get_list(user, list_id, *, edit=False, delete=False):
    custom_list = CustomList.objects.select_related("owner").get(id=list_id)
    allowed = (
        custom_list.user_can_delete(user)
        if delete
        else custom_list.user_can_edit(user)
        if edit
        else custom_list.user_can_view(user)
    )
    if not allowed:
        raise ApiError("List not found", status=404, code="not_found")
    return custom_list


@api_view(["GET", "POST", "DELETE"])
def list_detail(request, list_id):
    """Get list items, update the list (POST), or delete it (DELETE)."""
    if request.method == "DELETE":
        _get_list(request.user, list_id, delete=True).delete()
        return {"ok": True}

    if request.method == "POST":
        custom_list = _get_list(request.user, list_id, edit=True)
        if "name" in request.data:
            custom_list.name = str(request.data["name"]).strip()[:255]
        if "description" in request.data:
            custom_list.description = str(request.data["description"])
        custom_list.save()
        return {"list": _list_dict(custom_list, request.user)}

    custom_list = _get_list(request.user, list_id)
    items = custom_list.items.all()
    media_type = request.GET.get("media_type")
    if media_type and media_type != "all":
        items = items.filter(media_type=media_type)
    if request.GET.get("q"):
        items = items.filter(title__icontains=request.GET["q"])
    sort = request.GET.get("sort", "date_added")
    order = {
        "title": [F("title").asc(nulls_last=True), "season_number", "episode_number"],
        "media_type": ["media_type", "title"],
    }.get(sort, ["-customlistitem__date_added"])
    items = items.order_by(*order)

    paginator = Paginator(items, min(int(request.GET.get("page_size", 40)), 100))
    page = paginator.get_page(request.GET.get("page", 1))
    page_items = list(page.object_list)
    media_by_item = BasicMedia.objects.fetch_media_for_items(
        {i.media_type for i in page_items},
        [i.id for i in page_items],
        request.user,
    )
    results = []
    for item in page_items:
        data = item_dict(item)
        data["tracked"] = tracked_summary(media_by_item.get(item.id))
        results.append(data)

    return {
        "list": _list_dict(custom_list, request.user),
        "page": page.number,
        "total_pages": paginator.num_pages,
        "total": paginator.count,
        "has_next": page.has_next(),
        "results": results,
    }


@api_view(["GET"])
def lists_for_item(request):
    """All lists with whether they contain the given item (creates the Item)."""
    media_type = _check_media_type(
        request.GET.get("media_type", ""),
        set(MediaTypes.values),
    )
    source = _check_source(request.GET.get("source", ""))
    media_id = str(require(request.GET, "media_id")[0])
    season_number = opt_int(request.GET.get("season_number"))
    episode_number = opt_int(request.GET.get("episode_number"))
    item = Item.objects.filter(
        media_id=media_id,
        source=source,
        media_type=media_type,
        season_number=season_number,
        episode_number=episode_number,
    ).first()
    if item is None:
        metadata = services.get_media_metadata(
            media_type,
            media_id,
            source,
            [season_number],
            episode_number,
        )
        item = Item.objects.create(
            media_id=media_id,
            source=source,
            media_type=media_type,
            season_number=season_number,
            episode_number=episode_number,
            title=metadata["title"],
            image=metadata["image"],
        )
    custom_lists = CustomList.objects.get_user_lists_with_item(request.user, item)
    return {
        "item": item_dict(item),
        "lists": [
            {"id": cl.id, "name": cl.name, "has_item": cl.has_item}
            for cl in custom_lists
        ],
    }


@api_view(["POST"])
def list_toggle(request):
    """Add the item to the list, or remove it if already there."""
    item_id, list_id = require(request.data, "item_id", "list_id")
    item = Item.objects.get(id=int(item_id))
    custom_list = (
        CustomList.objects.filter(
            Q(owner=request.user) | Q(collaborators=request.user),
            id=int(list_id),
        )
        .distinct()
        .get()
    )
    if custom_list.items.filter(id=item.id).exists():
        custom_list.items.remove(item)
        has_item = False
    else:
        custom_list.items.add(item)
        has_item = True
    return {"list_id": custom_list.id, "item_id": item.id, "has_item": has_item}


# --- Statistics ---------------------------------------------------------------


@api_view(["GET"])
def statistics(request):
    """Library statistics for a date range (defaults to the last year)."""
    start_date, end_date = compat.activity_date_range(request)
    user_media, media_count = stats.get_user_media(request.user, start_date, end_date)
    status_distribution = stats.get_status_distribution(user_media)
    score_distribution, top_rated = stats.get_score_distribution(user_media)
    consumption = compat.consumption_stats(user_media, media_count)

    statuses = {}
    for dataset in status_distribution["datasets"]:
        statuses[str(dataset["label"])] = dataset["total"]
    by_type = {}
    labels = status_distribution["labels"]
    for dataset in status_distribution["datasets"]:
        for index, label in enumerate(labels):
            by_type.setdefault(str(label), {})[str(dataset["label"])] = dataset[
                "data"
            ][index]

    top = []
    for media in list(top_rated)[:20]:
        try:
            top.append(
                {
                    "media_type": media.item.media_type,
                    "item": item_dict(media.item),
                    "score": float(media.score) if media.score is not None else None,
                },
            )
        except AttributeError:
            continue

    scores = score_distribution.get("datasets") or []
    score_hist = {
        "labels": score_distribution.get("labels", []),
        "datasets": [
            {"label": str(d.get("label")), "data": d.get("data", [])} for d in scores
        ],
        "average": score_distribution.get("average_score"),
        "total_scored": score_distribution.get("total_scored"),
    }

    return {
        "start_date": start_date,
        "end_date": end_date,
        "media_count": media_count,
        "status_totals": statuses,
        "status_by_type": by_type,
        "consumption": [
            {
                "media_type": c["media_type"],
                "value": c["value"],
                "descriptor": str(c["descriptor"]),
            }
            for c in consumption
        ],
        "score_distribution": score_hist,
        "top_rated": top,
    }

