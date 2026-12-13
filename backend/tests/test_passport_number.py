"""A tenant without a Kenyan ID can be added with their passport number."""
from __future__ import annotations

import pytest
from rest_framework.test import APIClient

from apps.accounts.models import User


def _add(landlord, **fields):
    api = APIClient()
    api.force_authenticate(user=landlord)
    return api.post(
        "/api/v1/auth/register/",
        {"phone_number": "0799000555", "first_name": "Amani", "last_name": "Okello",
         "role": "tenant", **fields},
        format="json",
    )


@pytest.mark.django_db
class TestPassportNumber:
    def test_a_tenant_can_be_added_with_a_passport_instead_of_an_id(self, landlord):
        assert _add(landlord, passport_number="AK1234567").status_code == 201

    def test_the_passport_number_is_kept(self, landlord):
        _add(landlord, passport_number="AK1234567")
        assert User.objects.get(phone_number="+254799000555").passport_number == "AK1234567"

    def test_spaces_and_lower_case_are_tidied(self, landlord):
        _add(landlord, passport_number="ak 123 4567")
        assert User.objects.get(phone_number="+254799000555").passport_number == "AK1234567"

    def test_a_number_with_symbols_is_refused(self, landlord):
        assert _add(landlord, passport_number="AK-12/34").status_code == 400

    def test_the_same_passport_cannot_be_on_two_tenants(self, landlord):
        User.objects.create_user(phone_number="+254799000666", role="tenant", passport_number="AK1234567")
        assert _add(landlord, passport_number="AK1234567").status_code == 400

    def test_no_id_or_passport_is_still_allowed(self, landlord):
        assert _add(landlord).status_code == 201
