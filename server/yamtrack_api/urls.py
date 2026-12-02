from django.urls import path

from . import views

urlpatterns = [
    path("ping", views.ping),
    path("auth/login", views.login),
    path("me", views.me),
    path("messages", views.messages),
    path("home", views.home),
    path("library/counts", views.library_counts),
    path("library/<str:media_type>", views.library),
    path("search", views.search),
    path("sources", views.sources),
    path(
        "media/<str:source>/tv/<str:media_id>/season/<int:season_number>",
        views.season_detail,
    ),
    path("media/<str:source>/<str:media_type>/<str:media_id>", views.media_detail),
    path("track/save", views.media_save),
    path("track/delete", views.media_delete),
    path("track/progress", views.media_progress),
    path("track/sync", views.sync_metadata),
    path("episodes/watch", views.episode_watch),
    path("episodes/unwatch", views.episode_unwatch),
    path("episodes/delete_watch", views.episode_delete_watch),
    path("history/<str:source>/<str:media_type>/<str:media_id>", views.history),
    path("history/delete", views.history_delete),
    path("calendar", views.calendar),
    path("calendar/reload", views.calendar_reload),
    path("lists", views.lists),
    path("lists/for_item", views.lists_for_item),
    path("lists/toggle", views.list_toggle),
    path("lists/<int:list_id>", views.list_detail),
    path("statistics", views.statistics),
]
