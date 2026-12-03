"""Money paid before its bill exists is recorded against the tenant and kept
for the next bill; how a hand-entered payment was made can be corrected, with
a record; and a tenant can be set to pay a bank account instead of the paybill."""
from __future__ import annotations

from datetime import date, timedelta
from decimal import Decimal

import pytest
from rest_framework.test import APIClient

from apps.notifications import tasks as notification_tasks
from apps.payments.models import Invoice, Payment, PaymentAccount, PaymentCorrection, TenancyCredit
from apps.payments.services import apply_credit, how_to_pay
from apps.payments.tasks import bill_text


@pytest.fixture
def texts(monkeypatch):
    sent = []
    monkeypatch.setattr(notification_tasks.send_sms, "delay", lambda recipient_id, message, **k: sent.append((recipient_id, message)))
    return sent


@pytest.fixture
def bank(landlord):
    return PaymentAccount.objects.create(
        owner=landlord, kind=PaymentAccount.Kind.BANK, bank_name="KCB",
        account_name="Maria Goretti Ltd", account_number="1234569778",
    )


def _api(user):
    api = APIClient()
    api.force_authenticate(user=user)
    return api


def _ahead(landlord, tenancy, amount="25500", method="bank", **extra):
    fields = {"bank_name": "Pesalink", "bank_reference": "PL123ABC"} if method == "bank" else {}
    return _api(landlord).post(
        "/api/v1/payments/record/",
        {"tenancy": tenancy.id, "method": method, "amount": amount, "keep_extra": True, **fields, **extra},
        format="json",
    )


def _next_bill(tenancy):
    start = date.today().replace(day=1) + timedelta(days=32)
    return Invoice.objects.create(
        tenancy=tenancy, invoice_number="INV-NEXT", period_start=start.replace(day=1),
        period_end=start.replace(day=28), due_date=start.replace(day=5), amount_due=Decimal("27700"),
    )


@pytest.mark.django_db
class TestPayingAhead:
    def test_it_is_kept_as_credit(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        assert TenancyCredit.objects.get(tenancy=tenancy).remaining == Decimal("25500")

    def test_the_credit_says_who_entered_it(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        assert TenancyCredit.objects.get(tenancy=tenancy).recorded_by == landlord

    def test_it_clears_what_is_still_owed_first(self, landlord, invoice, texts):
        _ahead(landlord, invoice.tenancy, amount="20000")
        assert TenancyCredit.objects.get(tenancy=invoice.tenancy).remaining == Decimal("20000") - invoice.amount_due

    def test_the_receipt_names_pesalink_and_its_reference(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        assert "Paid by: Pesalink\nRef: PL123ABC" in texts[0][1]

    def test_the_receipt_says_it_is_kept_for_the_next_bill(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        assert texts[0][1].endswith("Kept for next bill: KES 25,500")

    def test_a_bank_payment_needs_its_reference(self, landlord, tenancy, texts):
        assert _ahead(landlord, tenancy, bank_reference="").status_code == 400

    def test_the_same_reference_twice_is_refused(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        assert _ahead(landlord, tenancy).status_code == 400

    def test_the_same_reference_twice_texts_once(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        _ahead(landlord, tenancy)
        assert len(texts) == 1

    def test_cash_can_be_paid_ahead(self, landlord, tenancy, texts):
        assert _ahead(landlord, tenancy, method="cash").status_code == 201

    def test_another_landlords_tenant_is_not_found(self, tenant, tenancy, texts):
        other = type(tenant).objects.create_user(phone_number="+254700999000", password="x-Pass-1", role="landlord")
        assert _ahead(other, tenancy).status_code == 404

    def test_the_next_bill_takes_the_credit(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        bill = _next_bill(tenancy)
        apply_credit(tenancy)
        bill.refresh_from_db()
        assert bill.balance == Decimal("2200")

    def test_the_payment_made_from_it_says_who_entered_it(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        _next_bill(tenancy)
        apply_credit(tenancy)
        assert Payment.objects.get(invoice__tenancy=tenancy).recorded_by == landlord

    def test_the_payment_made_from_it_keeps_the_reference(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        _next_bill(tenancy)
        apply_credit(tenancy)
        assert Payment.objects.get(invoice__tenancy=tenancy).bank_reference == "PL123ABC"


@pytest.mark.django_db
class TestMoreThanIsOwed:
    """Extra money is only kept as credit once the landlord confirms it."""

    def test_it_is_refused_without_confirming(self, landlord, invoice, texts):
        assert _ahead(landlord, invoice.tenancy, amount="99000", keep_extra=None).status_code == 400

    def test_nothing_is_recorded_when_refused(self, landlord, invoice, texts):
        _ahead(landlord, invoice.tenancy, amount="99000", keep_extra=None)
        assert not Payment.objects.filter(invoice=invoice).exists()

    def test_no_receipt_is_sent_when_refused(self, landlord, invoice, texts):
        _ahead(landlord, invoice.tenancy, amount="99000", keep_extra=None)
        assert texts == []

    def test_the_refusal_says_how_much_is_extra(self, landlord, invoice, texts):
        res = _ahead(landlord, invoice.tenancy, amount="99000", keep_extra=None)
        assert Decimal(res.data["extra"]) == Decimal("99000") - invoice.amount_due

    def test_it_warns_when_the_extra_is_a_deposit_already_marked_paid(self, landlord, invoice, texts):
        tenancy = invoice.tenancy
        type(tenancy).objects.filter(pk=tenancy.pk).update(deposit_paid=True, deposit_amount=Decimal("23500"))
        amount = invoice.amount_due + Decimal("23500")
        res = _ahead(landlord, tenancy, amount=str(amount), keep_extra=None)
        assert "deposit of KES 23,500 is already marked as paid" in res.data["error"]

    def test_an_mpesa_payment_on_a_bill_is_refused_too(self, landlord, invoice, texts):
        res = _api(landlord).post("/api/v1/payments/record/", {
            "invoice": invoice.id, "method": "mpesa", "amount": "99000", "mpesa_receipt_number": "UL3IQ4PU02",
        }, format="json")
        assert res.data["code"] == "extra_not_confirmed"

    def test_the_exact_amount_needs_no_confirming(self, landlord, invoice, texts):
        res = _ahead(landlord, invoice.tenancy, amount=str(invoice.amount_due), keep_extra=None)
        assert res.status_code == 201


@pytest.mark.django_db
class TestCorrectingAPayment:
    def _cash(self, landlord, invoice):
        response = _api(landlord).post(
            "/api/v1/payments/record/", {"invoice": invoice.id, "method": "cash", "amount": "5000"}, format="json",
        )
        return Payment.objects.get(pk=response.data["id"])

    def _correct(self, landlord, payment, **body):
        return _api(landlord).post(f"/api/v1/payments/{payment.pk}/correct/", body, format="json")

    def test_cash_can_be_changed_to_pesalink(self, landlord, invoice, texts):
        payment = self._cash(landlord, invoice)
        self._correct(landlord, payment, method="bank", bank_name="Pesalink", bank_reference="PL9")
        payment.refresh_from_db()
        assert (payment.method, payment.bank_name, payment.bank_reference) == ("bank", "Pesalink", "PL9")

    def test_the_amount_stays(self, landlord, invoice, texts):
        payment = self._cash(landlord, invoice)
        self._correct(landlord, payment, method="mpesa", mpesa_receipt_number="UK4L815CKH", amount="1")
        payment.refresh_from_db()
        assert payment.amount == Decimal("5000")

    def test_the_change_is_kept_on_record(self, landlord, invoice, texts):
        payment = self._cash(landlord, invoice)
        self._correct(landlord, payment, method="mpesa", mpesa_receipt_number="UK4L815CKH")
        correction = PaymentCorrection.objects.get(payment=payment)
        assert (correction.before["method"], correction.after["mpesa_receipt_number"], correction.changed_by) == (
            "cash", "UK4L815CKH", landlord)

    def test_no_text_is_sent(self, landlord, invoice, texts):
        payment = self._cash(landlord, invoice)
        self._correct(landlord, payment, method="mpesa", mpesa_receipt_number="UK4L815CKH")
        assert len(texts) == 1

    def test_a_code_already_used_is_refused(self, landlord, invoice, texts):
        Payment.objects.create(
            invoice=invoice, method="mpesa", amount=Decimal("1"), status="confirmed",
            mpesa_receipt_number="UK4L815CKH", idempotency_key="x", paid_at=invoice.created_at,
        )
        payment = self._cash(landlord, invoice)
        assert self._correct(landlord, payment, method="mpesa", mpesa_receipt_number="UK4L815CKH").status_code == 400

    def test_one_that_arrived_by_itself_cannot_be_changed(self, landlord, invoice, texts):
        payment = Payment.objects.create(
            invoice=invoice, method="mpesa", amount=Decimal("1"), status="confirmed",
            mpesa_receipt_number="UK4L815CKH", idempotency_key="x", paid_at=invoice.created_at,
        )
        assert self._correct(landlord, payment, method="cash").status_code == 400

    def test_a_code_corrected_away_cannot_be_recorded_again(self, landlord, invoice, texts):
        _api(landlord).post("/api/v1/payments/record/", {
            "invoice": invoice.id, "method": "mpesa", "amount": "5000", "mpesa_receipt_number": "UK4L815CKH",
        }, format="json")
        payment = Payment.objects.get(invoice=invoice)
        self._correct(landlord, payment, method="mpesa", mpesa_receipt_number="UK4S88RZHZ")
        again = _api(landlord).post("/api/v1/payments/record/", {
            "invoice": invoice.id, "method": "mpesa", "amount": "5000", "mpesa_receipt_number": "UK4L815CKH",
        }, format="json")
        assert again.status_code == 400

    def test_a_code_held_on_credit_cannot_be_given_to_another_payment(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy, method="mpesa", mpesa_receipt_number="UK4L815CKH")
        bill = _next_bill(tenancy)
        Invoice.objects.filter(pk=bill.pk).update(amount_due=Decimal("99000"))
        again = _api(landlord).post("/api/v1/payments/record/", {
            "invoice": bill.id, "method": "cash", "amount": "1",
        }, format="json")
        payment = Payment.objects.get(pk=again.data["id"])
        assert self._correct(landlord, payment, method="mpesa", mpesa_receipt_number="UK4L815CKH").status_code == 400

    def test_credit_waiting_for_its_bill_can_be_corrected(self, landlord, tenancy, texts):
        _ahead(landlord, tenancy)
        credit = TenancyCredit.objects.get(tenancy=tenancy)
        _api(landlord).post(f"/api/v1/payments/credits/{credit.pk}/correct/",
                            {"method": "bank", "bank_name": "Pesalink", "bank_reference": "REAL123"}, format="json")
        credit.refresh_from_db()
        assert credit.source_fields["bank_reference"] == "REAL123"


@pytest.mark.django_db
class TestATenantWhoPaysByBank:
    def test_their_bill_gives_the_bank_account(self, tenancy, invoice, bank):
        tenancy.pay_account = bank
        tenancy.save(update_fields=["pay_account"])
        assert bill_text(tenancy, invoice).endswith(
            "Bank: KCB\nAccount name: Maria Goretti Ltd\nAccount no: 1234569778\nReference: A1")

    def test_their_bill_leaves_out_the_paybill(self, tenancy, invoice, bank):
        tenancy.pay_account = bank
        tenancy.save(update_fields=["pay_account"])
        assert "Paybill" not in bill_text(tenancy, invoice)

    def test_their_reminders_give_the_bank_account(self, tenancy, bank):
        tenancy.pay_account = bank
        tenancy.save(update_fields=["pay_account"])
        assert how_to_pay(tenancy) == "Pay to KCB account 1234569778 (Maria Goretti Ltd), ref A1."

    def test_everyone_else_still_pays_the_paybill(self, tenancy, invoice, bank):
        assert "Paybill" in bill_text(tenancy, invoice) or "Till" in bill_text(tenancy, invoice)

    def test_the_landlord_can_set_it(self, landlord, tenancy, bank):
        _api(landlord).patch(f"/api/v1/tenants/tenancies/{tenancy.id}/", {"pay_account": bank.id}, format="json")
        tenancy.refresh_from_db()
        assert tenancy.pay_account == bank

    def test_another_landlords_account_is_refused(self, landlord, tenancy):
        other = type(landlord).objects.create_user(phone_number="+254700999000", password="x-Pass-1", role="landlord")
        theirs = PaymentAccount.objects.create(owner=other, kind=PaymentAccount.Kind.BANK, bank_name="X")
        response = _api(landlord).patch(f"/api/v1/tenants/tenancies/{tenancy.id}/", {"pay_account": theirs.id}, format="json")
        assert response.status_code == 400

    def test_their_app_shows_the_bank_account(self, tenant, tenancy, invoice, bank):
        tenancy.pay_account = bank
        tenancy.save(update_fields=["pay_account"])
        bill = _api(tenant).get(f"/api/v1/payments/invoices/{invoice.id}/").data
        assert bill["pay_bank"]["account_number"] == "1234569778"
