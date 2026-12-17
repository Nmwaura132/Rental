"""A tenant can have their texts sent to a second number as well."""
from __future__ import annotations

import pytest
from rest_framework.test import APIClient

from apps.accounts.models import User
from apps.notifications import tasks
from apps.notifications.models import Notification

FIRST, SECOND = "+254799000555", "+254799000777"


class _Reply:
    def __init__(self, status_code):
        self.status_code = status_code
        self.ok = status_code == 200
        self.text = ""

    def json(self):
        return {"status": self.ok, "messageId": "msg-1"}


@pytest.fixture
def two_phones(db):
    return User.objects.create_user(
        phone_number=FIRST, second_phone_number="0799 000 777", role="tenant", first_name="Dorothy")


@pytest.fixture
def phones_texted(monkeypatch):
    """Runs queued texts in-process and lists the numbers they went to."""
    numbers = []

    def post(url, json, headers, timeout):
        numbers.append(json["phone"])
        return _Reply(200)

    monkeypatch.setattr(tasks._requests, "post", post)
    monkeypatch.setattr(tasks.send_sms, "delay", lambda *a, **kw: tasks.send_sms.apply(args=a, kwargs=kw))
    return numbers


def _add(landlord, **fields):
    api = APIClient()
    api.force_authenticate(user=landlord)
    return api.post(
        "/api/v1/auth/register/",
        {"phone_number": "0799000555", "first_name": "Dorothy", "last_name": "Imbayi", "role": "tenant", **fields},
        format="json",
    )


class TestWhereTextsGo:
    def test_both_numbers_are_texted(self, two_phones, phones_texted):
        tasks.send_sms.delay(two_phones.id, "Rent is due")
        assert sorted(phones_texted) == [FIRST, SECOND]

    def test_one_number_is_texted_once(self, tenant, phones_texted):
        tasks.send_sms.delay(tenant.id, "Rent is due")
        assert phones_texted == [tenant.phone_number]

    def test_the_same_number_given_twice_is_texted_once(self, two_phones, phones_texted):
        User.objects.filter(pk=two_phones.pk).update(second_phone_number=FIRST)
        tasks.send_sms.delay(two_phones.id, "Rent is due")
        assert phones_texted == [FIRST]

    def test_each_text_records_its_number(self, two_phones, phones_texted):
        tasks.send_sms.delay(two_phones.id, "Rent is due")
        assert set(Notification.objects.values_list("sent_to", flat=True)) == {FIRST, SECOND}

    def test_retrying_the_first_number_does_not_repeat_the_second(self, two_phones, phones_texted, monkeypatch):
        numbers = []

        def post(url, json, headers, timeout):
            numbers.append(json["phone"])
            return _Reply(503 if json["phone"] == FIRST else 200)

        monkeypatch.setattr(tasks._requests, "post", post)
        tasks.send_sms.delay(two_phones.id, "Rent is due")
        assert numbers.count(SECOND) == 1


class TestCodesStayOnTheMainNumber:
    @pytest.fixture(autouse=True)
    def open_to_tenants(self, two_phones):
        # Staff accounts are the ones that sign in with codes.
        User.objects.filter(pk=two_phones.pk).update(role="landlord")

    def test_a_sign_in_code(self, phones_texted):
        APIClient().post("/api/v1/auth/login/request-code/", {"phone_number": FIRST}, format="json")
        assert phones_texted == [FIRST]

    def test_a_password_reset_code(self, phones_texted):
        APIClient().post("/api/v1/auth/password-reset/request/", {"phone_number": FIRST}, format="json")
        assert phones_texted == [FIRST]


@pytest.mark.django_db
class TestAddingTheSecondNumber:
    def test_it_is_kept_in_full_form(self, landlord):
        _add(landlord, second_phone_number="0799000777")
        assert User.objects.get(phone_number=FIRST).second_phone_number == SECOND

    def test_a_bad_number_is_refused(self, landlord):
        assert _add(landlord, second_phone_number="12345").status_code == 400
