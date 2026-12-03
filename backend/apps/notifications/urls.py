from django.urls import path
from .views import MarkReadView, MessageTenantsView, NotificationListView, SentMessagesView, UnreadCountView

urlpatterns = [
    path("", NotificationListView.as_view(), name="notifications"),
    path("unread-count/", UnreadCountView.as_view(), name="notifications-unread-count"),
    path("mark-read/", MarkReadView.as_view(), name="notifications-mark-read"),
    path("sent/", SentMessagesView.as_view(), name="notifications-sent"),
    path("message-tenants/", MessageTenantsView.as_view(), name="message-tenants"),
]
