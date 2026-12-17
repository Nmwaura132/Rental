from rest_framework import serializers
from .models import Notification


class NotificationSerializer(serializers.ModelSerializer):
    # The app keys its unread styling off this name.
    is_read = serializers.SerializerMethodField()

    class Meta:
        model = Notification
        fields = [
            "id", "channel", "subject", "message", "status",
            "sent_at", "read_at", "is_read", "created_at",
        ]
        read_only_fields = fields

    def get_is_read(self, obj) -> bool:
        return obj.read_at is not None


class SentMessageSerializer(serializers.ModelSerializer):
    """A text as the landlord sees it in their sent list. The provider's error
    is left out: it can carry account details, and "failed" is what they need."""

    tenant_name = serializers.CharField(source="recipient.get_full_name", read_only=True)
    unit_number = serializers.CharField(read_only=True)
    property_name = serializers.CharField(read_only=True)

    class Meta:
        model = Notification
        fields = [
            "id", "channel", "message", "status", "sent_at", "created_at",
            "tenant_name", "unit_number", "property_name", "sent_to",
        ]
        read_only_fields = fields
