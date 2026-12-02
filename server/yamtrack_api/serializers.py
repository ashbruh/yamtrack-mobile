"""Turn Yamtrack model instances into plain JSON-friendly dicts."""

from django.utils import timezone

from app.models import MediaTypes
from events.models import SentinelDatetime

# 9999-12-31 is Yamtrack's "release date unknown" placeholder in every version.
UNKNOWN_YEAR = 9999


def item_dict(item):
    """Serialize an app.Item."""
    if item is None:
        return None
    return {
        "id": item.id,
        "media_id": str(item.media_id),
        "source": item.source,
        "media_type": item.media_type,
        "title": item.title,
        "image": item.image,
        "season_number": item.season_number,
        "episode_number": item.episode_number,
    }


def is_sentinel_time(dt):
    """True when a datetime only carries a date (time unknown)."""
    return (
        dt.hour == SentinelDatetime.HOUR
        and dt.minute == SentinelDatetime.MINUTE
        and dt.second == SentinelDatetime.SECOND
    )


def event_dict(event, include_item=True):
    """Serialize an events.Event."""
    if event is None:
        return None
    dt = event.datetime
    data = {
        "id": event.id,
        "datetime": dt,
        "content_number": event.content_number,
        # The time of day is unknown; only the date is meaningful.
        "time_unknown": is_sentinel_time(dt),
        # The release date itself is unknown (far-future placeholder).
        "date_unknown": dt.year >= UNKNOWN_YEAR,
        "title": str(event),
    }
    if include_item:
        data["item"] = item_dict(event.item)
    return data


def episode_dict(episode):
    """Serialize an app.Episode (one watch of an episode)."""
    return {
        "id": episode.id,
        "episode_number": episode.item.episode_number,
        "season_number": episode.item.season_number,
        "end_date": episode.end_date,
        "notes": getattr(episode, "notes", ""),
        "created_at": episode.created_at,
    }


def _score(value):
    return float(value) if value is not None else None


def _next_event(media):
    if hasattr(media, "next_event"):
        return media.next_event
    events = getattr(media.item, "prefetched_events", None)
    if events is None:
        return None
    now = timezone.now()
    future = sorted(
        (e for e in events if e.datetime > now),
        key=lambda e: e.datetime,
    )
    return future[0] if future else None


def media_dict(media, media_type=None, *, include_children=False):
    """Serialize a user media entry (Movie, Anime, TV, Season, ...)."""
    media_type = media_type or media.item.media_type
    data = {
        "id": media.id,
        "media_type": media_type,
        "item": item_dict(media.item),
        "status": media.status,
        "score": _score(media.score),
        "progress": media.progress,
        "max_progress": getattr(media, "max_progress", None),
        "progressed_at": media.progressed_at,
        "start_date": media.start_date,
        "end_date": media.end_date,
        "notes": media.notes,
        "created_at": media.created_at,
        "repeats": getattr(media, "repeats", None),
    }

    if media_type in (MediaTypes.TV.value, MediaTypes.SEASON.value):
        data["next_event"] = None
    else:
        data["next_event"] = event_dict(_next_event(media), include_item=False)

    if media_type == MediaTypes.SEASON.value:
        data["next_event"] = event_dict(_next_event(media), include_item=False)
        if include_children:
            data["episodes"] = [episode_dict(e) for e in media.episodes.all()]
    elif media_type == MediaTypes.TV.value:
        data["last_watched"] = media.last_watched
        seasons = sorted(
            media.seasons.all(),
            key=lambda s: s.item.season_number,
        )
        data["seasons"] = [
            {
                "id": s.id,
                "season_number": s.item.season_number,
                "status": s.status,
                "score": _score(s.score),
                "progress": s.progress,
                "image": s.item.image,
            }
            for s in seasons
        ]
    return data


def tracked_summary(media):
    """Small tracking summary attached to search / related results."""
    if media is None:
        return None
    return {
        "id": media.id,
        "status": media.status,
        "score": _score(media.score),
        "progress": media.progress,
        "max_progress": getattr(media, "max_progress", None),
    }


def enriched_list(enriched):
    """Serialize helpers.enrich_items_with_user_data output."""
    results = []
    for entry in enriched:
        data = dict(entry["item"])
        data["media_id"] = str(data.get("media_id"))
        data["tracked"] = tracked_summary(entry["media"])
        results.append(data)
    return results
