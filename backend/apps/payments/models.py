from django.core.exceptions import ValidationError
from django.conf import settings
from django.db import models
from apps.tenants.models import Tenancy


class Invoice(models.Model):
    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        PAID = "paid", "Paid"
        PARTIALLY_PAID = "partially_paid", "Partially Paid"
        OVERDUE = "overdue", "Overdue"
        CANCELLED = "cancelled", "Cancelled"

    tenancy = models.ForeignKey(Tenancy, on_delete=models.PROTECT, related_name="invoices", db_index=True)
    invoice_number = models.CharField(max_length=20, unique=True, db_index=True)
    amount_due = models.DecimalField(max_digits=10, decimal_places=2)
    amount_paid = models.DecimalField(max_digits=10, decimal_places=2, default=0)
    due_date = models.DateField(db_index=True)
    status = models.CharField(max_length=20, choices=Status.choices, default=Status.PENDING, db_index=True)
    period_start = models.DateField()
    period_end = models.DateField()
    notes = models.TextField(blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "invoices"
        ordering = ["-due_date"]
        constraints = [
            models.CheckConstraint(condition=models.Q(amount_due__gt=0), name="invoice_amount_due_positive"),
            models.CheckConstraint(condition=models.Q(amount_paid__gte=0), name="invoice_amount_paid_nonnegative"),
            models.CheckConstraint(condition=models.Q(period_end__gte=models.F("period_start")), name="invoice_period_valid"),
            models.UniqueConstraint(fields=["tenancy", "period_start"], name="invoice_tenancy_period_unique"),
        ]
        indexes = [
            models.Index(fields=["status", "due_date"]),
            models.Index(fields=["tenancy", "status"]),
        ]

    def __str__(self):
        return f"Invoice {self.invoice_number} — {self.status}"

    @property
    def balance(self):
        return self.amount_due - self.amount_paid


class Payment(models.Model):
    class Method(models.TextChoices):
        MPESA = "mpesa", "M-Pesa"
        AIRTEL = "airtel", "Airtel Money"
        BANK = "bank", "Bank Transfer"
        CASH = "cash", "Cash"
        CARD = "card", "Card"
        # The tenant's own deposit, applied to their unpaid bills when they move
        # out. No new money arrives, but the bill is settled and, for KRA, the
        # deposit becomes rent received at that point.
        DEPOSIT = "deposit", "Deposit applied"

    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        CONFIRMED = "confirmed", "Confirmed"
        FAILED = "failed", "Failed"
        REVERSED = "reversed", "Reversed"

    invoice = models.ForeignKey(Invoice, on_delete=models.PROTECT, related_name="payments", db_index=True)
    method = models.CharField(max_length=10, choices=Method.choices, db_index=True)
    status = models.CharField(max_length=10, choices=Status.choices, default=Status.PENDING, db_index=True)
    amount = models.DecimalField(max_digits=10, decimal_places=2)

    # M-Pesa specific fields
    mpesa_receipt_number = models.CharField(max_length=20, blank=True, null=True, unique=True)
    mpesa_transaction_id = models.CharField(max_length=40, blank=True, null=True)
    mpesa_phone = models.CharField(max_length=15, blank=True, null=True)
    mpesa_account_ref = models.CharField(max_length=20, blank=True, null=True)  # unit number tenant used

    # Bank transfer specific fields
    bank_name = models.CharField(max_length=50, blank=True, null=True)      # e.g. KCB, Equity
    bank_account = models.CharField(max_length=40, blank=True, null=True)   # sender's account / phone
    bank_reference = models.CharField(max_length=100, blank=True, null=True) # bank transaction ref / slip no.
    bank_branch = models.CharField(max_length=80, blank=True, null=True)    # branch name (optional)

    # WHY not unique: one eTIMS receipt can cover a month settled in two or
    # three part-payments, so the same number legitimately appears on each of
    # them. Deliberately free text — KRA's format is theirs to change, and a
    # landlord copying a number off eTIMS Lite should never be blocked by our
    # guess at it.
    etims_receipt_number = models.CharField(
        max_length=50, blank=True, null=True,
        help_text="Receipt number from eTIMS for this rent, if one has been issued.",
    )

    # Idempotency — prevents double-recording webhook retries
    idempotency_key = models.CharField(max_length=60, unique=True, db_index=True)

    # WHY: a confirmed payment cannot be edited or deleted, so a cash entry made
    # by hand is permanent. Without this it was also anonymous — the record said
    # money arrived but not who said so. Null for payments that arrived through
    # M-Pesa or a bank feed, where no person entered them.
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="recorded_payments",
        help_text="The user who entered this payment by hand, if anyone did.",
    )

    # WHY: one M-Pesa payment can clear several bills, or leave credit for the
    # next. The receipt number is unique, so it sits on the first part only;
    # the other parts point back to it, so every part still traces to the
    # money that actually arrived.
    carried_from = models.ForeignKey(
        "self",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="carried_parts",
    )

    paid_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "payments"
        constraints = [
            models.CheckConstraint(condition=models.Q(amount__gt=0), name="payment_amount_positive"),
            models.CheckConstraint(
                condition=~models.Q(status="confirmed") | models.Q(paid_at__isnull=False),
                name="confirmed_payment_has_paid_at",
            ),
        ]
        indexes = [
            models.Index(fields=["method", "status"]),
            models.Index(fields=["mpesa_receipt_number"]),
        ]

    def __str__(self):
        return f"{self.method} — KES {self.amount} ({self.status})"


    # The one thing that may still be written to a confirmed payment. The eTIMS
    # receipt is issued after the rent lands, so it can never be captured when
    # the payment is created — and KRA checks declared rent against it. Nothing
    # about the money itself is in here, which is the point: an update touching
    # any other field still fails.
    AMENDABLE_AFTER_CONFIRMATION = {"etims_receipt_number"}

    def save(self, *args, **kwargs):
        if self.pk:
            persisted_status = type(self).objects.only("status").get(pk=self.pk).status
            updating = set(kwargs.get("update_fields") or ())
            is_annotation = bool(updating) and updating <= self.AMENDABLE_AFTER_CONFIRMATION
            if persisted_status == self.Status.CONFIRMED and not is_annotation:
                raise ValidationError("Confirmed payment records are immutable.")
        return super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        if self.status == self.Status.CONFIRMED:
            raise ValidationError("Confirmed payment records cannot be deleted.")
        return super().delete(*args, **kwargs)


class MpesaSTKRequest(models.Model):
    """Tracks every STK Push initiation and its callback outcome."""

    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        SUCCESS = "success", "Success"
        FAILED = "failed", "Failed"
        CANCELLED = "cancelled", "Cancelled by User"
        REQUIRES_REVIEW = "requires_review", "Requires Review"

    # Populated on initiation
    checkout_request_id = models.CharField(max_length=100, unique=True, db_index=True)
    merchant_request_id = models.CharField(max_length=100, db_index=True)
    phone = models.CharField(max_length=15)
    amount = models.DecimalField(max_digits=10, decimal_places=2)
    account_ref = models.CharField(max_length=12)
    invoice = models.ForeignKey(
        Invoice, on_delete=models.SET_NULL, null=True, blank=True, related_name="stk_requests"
    )
    status = models.CharField(max_length=15, choices=Status.choices, default=Status.PENDING, db_index=True)

    # Populated from callback
    result_code = models.IntegerField(null=True, blank=True)
    result_desc = models.TextField(blank=True)
    mpesa_receipt_number = models.CharField(max_length=20, blank=True, null=True, unique=True)
    raw_callback = models.JSONField(null=True, blank=True)

    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "mpesa_stk_requests"
        ordering = ["-created_at"]
        constraints = [
            models.CheckConstraint(condition=models.Q(amount__gt=0), name="stk_amount_positive"),
        ]

    def __str__(self):
        return f"STK {self.checkout_request_id[:20]} — {self.status}"


class BankPaymentNotification(models.Model):
    """Money that arrived but has not been placed against an invoice yet.

    Raw IPN / statement-poll records from KCB or Equity, and M-Pesa payments
    Kasa could not match. Reconciled to a Payment when matched.
    """

    class Bank(models.TextChoices):
        KCB = "kcb", "KCB"
        EQUITY = "equity", "Equity"
        MPESA = "mpesa", "M-Pesa"

    class Status(models.TextChoices):
        UNMATCHED = "unmatched", "Unmatched"
        MATCHED = "matched", "Matched"
        DUPLICATE = "duplicate", "Duplicate"

    bank = models.CharField(max_length=10, choices=Bank.choices, db_index=True)
    transaction_ref = models.CharField(max_length=100, db_index=True)
    amount = models.DecimalField(max_digits=10, decimal_places=2)
    payer_name = models.CharField(max_length=120, blank=True)
    payer_account = models.CharField(max_length=60, blank=True)  # sender's account / phone
    payment_ref = models.CharField(max_length=100, blank=True)  # reference tenant typed
    credited_at = models.DateTimeField()
    raw_payload = models.JSONField()
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.UNMATCHED, db_index=True)
    payment = models.OneToOneField(
        Payment, on_delete=models.SET_NULL, null=True, blank=True, related_name="bank_notification"
    )
    # WHY: ownership used to be inferred only by matching the typed reference
    # to one of a landlord's units — so a payment with a mistyped reference, the
    # very one that needs a human, belonged to nobody and was shown to nobody.
    # Set whenever the landlord is known; null only when nothing identifies them.
    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="unplaced_payments",
    )
    received_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "bank_payment_notifications"
        ordering = ["-credited_at"]
        constraints = [
            models.CheckConstraint(condition=models.Q(amount__gt=0), name="bank_notification_amount_positive"),
            models.UniqueConstraint(
                fields=["bank", "transaction_ref"],
                name="bank_transaction_reference_unique",
            ),
        ]
        indexes = [
            models.Index(fields=["bank", "status"]),
            models.Index(fields=["credited_at"]),
        ]

    def __str__(self):
        return f"{self.get_bank_display()} {self.transaction_ref} KES {self.amount} ({self.status})"


class InvoiceLineItem(models.Model):
    invoice = models.ForeignKey(Invoice, on_delete=models.CASCADE, related_name="line_items")
    description = models.CharField(max_length=120)
    charge_type = models.CharField(max_length=20)  # 'rent', 'water', 'electricity', etc.
    # Metered fields — null for flat charges
    previous_reading = models.DecimalField(max_digits=10, decimal_places=2, null=True, blank=True)
    current_reading = models.DecimalField(max_digits=10, decimal_places=2, null=True, blank=True)
    units_consumed = models.DecimalField(max_digits=10, decimal_places=2, null=True, blank=True)
    # When each meter reading was taken, so the bill can say "as of".
    previous_read_on = models.DateField(null=True, blank=True)
    current_read_on = models.DateField(null=True, blank=True)
    unit_price = models.DecimalField(max_digits=8, decimal_places=2, null=True, blank=True)
    amount = models.DecimalField(max_digits=10, decimal_places=2)

    class Meta:
        db_table = "invoice_line_items"
        ordering = ["id"]
        constraints = [
            models.CheckConstraint(condition=models.Q(amount__gte=0), name="invoice_line_amount_nonnegative"),
            models.CheckConstraint(
                condition=models.Q(previous_reading__isnull=True)
                | models.Q(current_reading__isnull=True)
                | models.Q(current_reading__gte=models.F("previous_reading")),
                name="invoice_line_meter_readings_valid",
            ),
        ]

    def __str__(self):
        return f"{self.description} — KES {self.amount}"


class TenancyCredit(models.Model):
    """Money a tenant paid beyond what they owed at the time.

    Kept against the tenancy and applied automatically to the next bill raised,
    so a tenant who paid ahead is not chased for money already handed over.
    It becomes a Payment only when it meets a bill, dated when it actually
    arrived, so totals and KRA figures fall in the month it was received.
    """

    tenancy = models.ForeignKey("tenants.Tenancy", on_delete=models.PROTECT, related_name="credits")
    # The incoming payment's key, so a retried callback cannot create it twice.
    idempotency_key = models.CharField(max_length=80, unique=True)
    amount = models.DecimalField(max_digits=10, decimal_places=2)
    remaining = models.DecimalField(max_digits=10, decimal_places=2)
    method = models.CharField(max_length=10, choices=Payment.Method.choices)
    paid_at = models.DateTimeField()
    # The receipt, phone and reference as they arrived, for the Payment made
    # when this credit is applied.
    source_fields = models.JSONField(default=dict)
    # The part of the same payment already applied to a bill, if any. Null
    # when the whole payment arrived before any bill existed.
    first_payment = models.ForeignKey(
        Payment, on_delete=models.PROTECT, null=True, blank=True, related_name="+"
    )
    # WHY: a payment entered by hand before its bill exists lives here until
    # the bill is raised, and the Payment made then must still say who said
    # the money arrived.
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT, null=True, blank=True, related_name="+"
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "tenancy_credits"
        ordering = ["created_at", "id"]
        constraints = [
            models.CheckConstraint(condition=models.Q(amount__gt=0), name="credit_amount_positive"),
            models.CheckConstraint(
                condition=models.Q(remaining__gte=0) & models.Q(remaining__lte=models.F("amount")),
                name="credit_remaining_within_amount",
            ),
        ]

    def __str__(self):
        return f"Credit KES {self.remaining} of {self.amount} on tenancy {self.tenancy_id}"


class PaymentAccount(models.Model):
    """Where one landlord's tenants pay: a paybill, a till, a bank account or cash.

    WHY per landlord rather than in settings: every landlord who signs up has
    their own paybill, and the bill, the SMS and the tenant's app must all name
    that landlord's, not the platform's.
    """

    class Kind(models.TextChoices):
        # Payments arrive by KCB's notification and are recorded on their own.
        KCB_PAYBILL = "kcb_paybill", "KCB paybill"
        # Shown to tenants; the landlord records what arrives.
        PAYBILL = "paybill", "Paybill"
        TILL = "till", "Till number"
        BANK = "bank", "Bank account"
        CASH = "cash", "Cash"

    class Status(models.TextChoices):
        # A KCB paybill waits here until KCB's notifications are switched on
        # for it; everything else is usable as soon as it is saved.
        CONNECTING = "connecting", "Connecting"
        ACTIVE = "active", "Active"

    # Mobile money a tenant can be told to pay to, best first: one recorded on
    # its own beats one the landlord types in.
    MOBILE_KINDS = (Kind.KCB_PAYBILL, Kind.PAYBILL, Kind.TILL)

    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="payment_accounts"
    )
    kind = models.CharField(max_length=12, choices=Kind.choices)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.ACTIVE)
    # Paybill or till number.
    number = models.CharField(max_length=12, blank=True, default="")
    # What goes before the house number in the account field: "623943#" makes
    # G1's account "623943#G1". Empty means the house number alone.
    account_prefix = models.CharField(max_length=20, blank=True, default="")
    bank_name = models.CharField(max_length=60, blank=True, default="")
    bank_branch = models.CharField(max_length=60, blank=True, default="")
    account_name = models.CharField(max_length=120, blank=True, default="")
    account_number = models.CharField(max_length=40, blank=True, default="")
    # NOTE: no longer read. KCB signs notifications with its own RSA key
    # (settings.KCB_IPN_PUBLIC_KEY), not a per-paybill secret; the column stays
    # until a migration drops it. Never sent to the app.
    ipn_secret = models.CharField(max_length=255, blank=True, default="")
    # A KCB notification is routed by the paybill number in it, so two
    # landlords cannot both claim one. A shared bank paybill (Caritas) is
    # different: there the account prefix tells landlords apart.
    # WHY a separate column: MySQL ignores a unique constraint with a
    # condition, but allows any number of NULLs in a unique column, so this
    # holds the number for KCB paybills only and NULL for everything else.
    kcb_number = models.CharField(max_length=12, null=True, blank=True, unique=True, editable=False)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "payment_accounts"
        ordering = ["created_at", "id"]

    def save(self, *args, **kwargs):
        self.kcb_number = self.number if self.kind == self.Kind.KCB_PAYBILL else None
        update_fields = kwargs.get("update_fields")
        if update_fields is not None and "number" in update_fields:
            kwargs["update_fields"] = {*update_fields, "kcb_number"}
        super().save(*args, **kwargs)

    def __str__(self):
        return f"{self.get_kind_display()} {self.number or self.account_number} ({self.owner_id})"


class PaymentCorrection(models.Model):
    """A change to how a recorded payment was made: its method or reference.

    WHY a record of each: a confirmed payment is otherwise unchangeable, so the
    only honest way to fix "marked cash, was Pesalink" is to keep what it said
    before, what it says now, and who changed it. The amount is never changed.
    Points at the payment, or at credit not yet placed on a bill.
    """

    payment = models.ForeignKey(Payment, on_delete=models.PROTECT, null=True, blank=True, related_name="corrections")
    credit = models.ForeignKey(TenancyCredit, on_delete=models.PROTECT, null=True, blank=True, related_name="corrections")
    changed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="+")
    before = models.JSONField()
    after = models.JSONField()
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "payment_corrections"
        ordering = ["created_at", "id"]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(payment__isnull=False) | models.Q(credit__isnull=False),
                name="correction_has_target",
            ),
        ]
