"""Home shows what came in against each of the last three months' bills, so
the landlord can swipe back without opening the statement."""
from __future__ import annotations

from decimal import Decimal

import pytest
from rest_framework.test import APIClient


def _months(landlord):
    api = APIClient()
    api.force_authenticate(user=landlord)
    return api.get("/api/v1/payments/dashboard/").data["collected_months"]


@pytest.mark.django_db
class TestCollectedByMonth:
    def test_it_gives_three_months(self, landlord, invoice):
        assert len(_months(landlord)) == 3

    def test_this_month_comes_first(self, landlord, invoice):
        assert _months(landlord)[0]["month"] == invoice.period_start

    def test_each_month_is_counted_against_its_own_bills(self, landlord, invoice):
        invoice.amount_paid = Decimal("5000")
        invoice.save(update_fields=["amount_paid"])
        first = _months(landlord)[0]
        assert (first["expected"], first["collected"]) == (invoice.amount_due, Decimal("5000"))

    def test_a_month_with_no_bills_is_empty(self, landlord, invoice):
        assert _months(landlord)[1]["expected"] == Decimal("0")
