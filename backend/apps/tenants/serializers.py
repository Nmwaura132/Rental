from rest_framework import serializers
from .models import (
    DepositSettlement,
    MaintenanceNote,
    MaintenanceRequest,
    SettlementDeduction,
    Tenancy,
)


class TenancySerializer(serializers.ModelSerializer):
    # Money already taken in hand when the tenant was added. Not stored on the
    # tenancy: each becomes a payment on the move-in bill.
    rent_paid = serializers.BooleanField(write_only=True, required=False, default=False)
    extras_paid = serializers.BooleanField(write_only=True, required=False, default=False)
    tenant_name = serializers.CharField(source="tenant.get_full_name", read_only=True)
    tenant_phone = serializers.CharField(source="tenant.phone_number", read_only=True)
    unit_number = serializers.CharField(source="unit.unit_number", read_only=True)
    property_name = serializers.CharField(source="unit.property.name", read_only=True)
    property_id = serializers.IntegerField(source="unit.property_id", read_only=True)
    tenancy_pdf_url = serializers.SerializerMethodField()

    class Meta:
        model = Tenancy
        fields = [
            "id", "tenant", "unit", "start_date", "end_date", "rent_amount",
            "deposit_amount", "deposit_paid", "rent_paid", "extras_paid", "status", "notes", "created_at",
            "tenant_name", "tenant_phone", "unit_number", "property_name", "property_id",
            "tenancy_pdf_url",
            "notice_given_at", "notice_effective_date", "notice_reason", "notice_given_by",
            "pay_account",
        ]
        # WHY read-only: notice is given through the give-notice action, which
        # fixes the effective date at the full notice period. Writable fields
        # here would let a client set any date it liked.
        read_only_fields = [
            "id", "document_key", "tenancy_pdf_url", "created_at",
            "notice_given_at", "notice_effective_date", "notice_reason", "notice_given_by",
        ]

    def validate_pay_account(self, account):
        """Only one of this landlord's own paybills, tills or bank accounts.
        Cash is not somewhere a tenant can be told to send money."""
        from apps.payments.models import PaymentAccount

        if account is None:
            return None
        unit = self.instance.unit if self.instance else None
        owner_id = unit.property.owner_id if unit else self.context["request"].user.id
        if account.owner_id != owner_id or account.kind == PaymentAccount.Kind.CASH:
            raise serializers.ValidationError("Choose one of your own paybills or bank accounts.")
        return account

    def get_tenancy_pdf_url(self, obj) -> str | None:
        if not obj.document_key:
            return None
        from django.conf import settings

        if not settings.USE_S3:
            return None
        from apps.core.private_files import private_file_url

        return private_file_url(obj.document_key)


class MaintenanceNoteSerializer(serializers.ModelSerializer):
    author_name = serializers.CharField(source="author.get_full_name", read_only=True)
    is_tenant = serializers.SerializerMethodField()

    class Meta:
        model = MaintenanceNote
        fields = ["id", "body", "author_name", "is_tenant", "created_at"]
        read_only_fields = ["id", "author_name", "is_tenant", "created_at"]

    def get_is_tenant(self, obj):
        return hasattr(obj.author, "is_tenant") and obj.author.is_tenant


class MaintenanceRequestSerializer(serializers.ModelSerializer):
    photo = serializers.ImageField(required=False, allow_null=True)
    notes_count = serializers.IntegerField(source="notes.count", read_only=True)
    # WHY: the mobile list tile destructures these for the landlord-side badges
    # (so the landlord knows whose unit a request belongs to without tapping in).
    # The model only has `tenancy` FK; we expose the joined names as read-only
    # fields so a single GET /maintenance/ call covers the list view's needs.
    tenant_name = serializers.CharField(source="tenancy.tenant.get_full_name", read_only=True)
    tenant_phone = serializers.CharField(source="tenancy.tenant.phone_number", read_only=True)
    unit_number = serializers.CharField(source="tenancy.unit.unit_number", read_only=True)
    property_name = serializers.CharField(source="tenancy.unit.property.name", read_only=True)
    property_id = serializers.IntegerField(source="tenancy.unit.property_id", read_only=True)

    class Meta:
        model = MaintenanceRequest
        fields = "__all__"
        read_only_fields = ["id", "created_at", "updated_at", "resolved_at"]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        data["photo"] = self._photo_url(instance)
        return data

    def _photo_url(self, obj):
        if not obj.photo:
            return None
        from django.conf import settings

        if settings.USE_S3:
            from apps.core.private_files import private_file_url

            return private_file_url(obj.photo.name)
        request = self.context.get("request")
        return request.build_absolute_uri(obj.photo.url) if request else obj.photo.url


class SettlementDeductionSerializer(serializers.ModelSerializer):
    class Meta:
        model = SettlementDeduction
        fields = ["description", "amount"]


class DepositSettlementSerializer(serializers.ModelSerializer):
    deductions = SettlementDeductionSerializer(many=True, read_only=True)

    class Meta:
        model = DepositSettlement
        fields = [
            "deposit_held", "applied_to_arrears", "deductions", "deductions_total",
            "refund_due", "tenant_owes", "credit_returned", "forfeited", "notes", "settled_at",
            "refunded_at", "refund_method", "refund_reference",
        ]
        read_only_fields = fields
