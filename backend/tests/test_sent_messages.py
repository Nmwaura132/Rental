"""A landlord can read back every text sent to their tenants."""
from __future__ import annotations

from datetime import timedelta

import pytest
from rest_framework.test import APIClient

from apps.notifications.models import Notification


def _text(user, message="Payment received."):
    return Notification.objects.create(recipient=user, channel=Notification.Channel.SMS, message=message)


def _sent(user, **params):
    client = APIClient()
    client.force_authenticate(user=user)
    return client.get("/api/v1/notifications/sent/", params)


@pytest.mark.django_db
class TestSentMessages:
    def test_the_landlord_sees_a_text_to_their_tenant(self, landlord, tenancy):
        _text(tenancy.tenant, "Welcome home.")
        assert _sent(landlord).data["results"][0]["message"] == "Welcome home."

    def test_it_names_the_house(self, landlord, tenancy):
        _text(tenancy.tenant)
        assert _sent(landlord).data["results"][0]["unit_number"] == tenancy.unit.unit_number

    def test_another_landlord_sees_nothing(self, landlord, tenancy):
        _text(tenancy.tenant)
        other = type(landlord).objects.create_user(phone_number="+254700999001", password="x-Pass-1", role="landlord")
        assert _sent(other).data["results"] == []

    def test_texts_from_before_the_tenancy_are_left_out(self, landlord, tenancy):
        earlier = _text(tenancy.tenant, "From a previous landlord.")
        Notification.objects.filter(pk=earlier.pk).update(created_at=tenancy.created_at - timedelta(days=1))
        assert _sent(landlord).data["results"] == []

    def test_a_tenant_cannot_read_the_list(self, tenancy):
        assert _sent(tenancy.tenant).status_code == 403

    def test_it_can_be_narrowed_to_one_tenancy(self, landlord, tenancy):
        _text(tenancy.tenant)
        assert len(_sent(landlord, tenancy=tenancy.pk + 1000).data["results"]) == 0

    def test_the_provider_error_is_not_shown(self, landlord, tenancy):
        Notification.objects.create(recipient=tenancy.tenant, channel="sms", message="x",
                                    status="failed", error="0402: Insufficient balance.")
        assert "error" not in _sent(landlord).data["results"][0]
