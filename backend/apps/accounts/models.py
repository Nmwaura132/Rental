from django.contrib.auth.models import AbstractBaseUser, BaseUserManager, PermissionsMixin
from django.core.validators import RegexValidator
from django.db import models
from django.utils import timezone

from apps.core.utils.kra import normalize_kra_pin, validate_kra_pin
from apps.core.utils.phone import validate_phone, normalize_phone


class UserManager(BaseUserManager):
    def create_user(self, phone_number, password=None, **extra_fields):
        if not phone_number:
            raise ValueError("Phone number is required")
        
        # Normalize on creation
        phone_number = normalize_phone(phone_number)
        
        extra_fields.setdefault("is_active", True)
        user = self.model(phone_number=phone_number, **extra_fields)
        user.set_password(password)
        user.save(using=self._db)
        return user

    def create_superuser(self, phone_number, password=None, **extra_fields):
        extra_fields.setdefault("is_staff", True)
        extra_fields.setdefault("is_superuser", True)
        extra_fields.setdefault("role", User.Role.LANDLORD)
        return self.create_user(phone_number, password, **extra_fields)


class User(AbstractBaseUser, PermissionsMixin):
    class Role(models.TextChoices):
        LANDLORD = "landlord", "Landlord"
        TENANT = "tenant", "Tenant"
        CARETAKER = "caretaker", "Caretaker"

    # Primary identifier is phone number (critical for M-Pesa matching)
    phone_number = models.CharField(
        max_length=15, 
        unique=True, 
        db_index=True,
        validators=[validate_phone],
        help_text="E.164 format (e.g. +254712345678)"
    )
    # Another number the person wants their texts on as well. Sign-in codes
    # never go here: whoever holds this phone must not be able to sign in.
    second_phone_number = models.CharField(
        max_length=15, blank=True, null=True, validators=[validate_phone],
    )
    email = models.EmailField(blank=True, null=True, unique=True)
    first_name = models.CharField(max_length=60)
    last_name = models.CharField(max_length=60)
    role = models.CharField(max_length=20, choices=Role.choices, default=Role.TENANT, db_index=True)
    created_by = models.ForeignKey(
        "self",
        on_delete=models.SET_NULL,
        related_name="created_accounts",
        null=True,
        blank=True,
    )

    # Kenya-specific identity fields
    national_id = models.CharField(max_length=20, blank=True, null=True, unique=True)
    # WHY separate from national_id: tenants from outside Kenya have no
    # Kenyan ID, and a passport number in the ID column would read as one.
    passport_number = models.CharField(
        max_length=12, blank=True, null=True, unique=True,
        validators=[RegexValidator(r"^[A-Z0-9]{6,12}$", "A passport number is 6 to 12 letters and digits.")],
    )
    # WHY validated: eRITS files the landlord's monthly return against this
    # PIN, so a typo misfiles their rent under a stranger's name.
    kra_pin = models.CharField(
        max_length=11, blank=True, null=True, validators=[validate_kra_pin]
    )  # e.g. A000000000A

    # Tenant profile fields
    occupation = models.CharField(max_length=100, blank=True, null=True)
    next_of_kin_name = models.CharField(max_length=120, blank=True, null=True)
    next_of_kin_phone = models.CharField(
        max_length=15,
        blank=True,
        null=True,
        validators=[validate_phone]
    )

    # ID document photos (stored in MinIO)
    id_front_photo = models.CharField(max_length=500, blank=True, null=True)
    id_back_photo = models.CharField(max_length=500, blank=True, null=True)

    is_active = models.BooleanField(default=True)
    is_staff = models.BooleanField(default=False)
    is_verified = models.BooleanField(default=False)  # phone/email verified

    date_joined = models.DateTimeField(default=timezone.now)
    last_login = models.DateTimeField(null=True, blank=True)

    objects = UserManager()

    USERNAME_FIELD = "phone_number"
    REQUIRED_FIELDS = ["first_name", "last_name"]

    class Meta:
        db_table = "users"
        indexes = [
            models.Index(fields=["role", "is_active"]),
        ]

    def save(self, *args, **kwargs):
        # Always normalize before saving to the DB
        if self.phone_number:
            self.phone_number = normalize_phone(self.phone_number)
        if self.second_phone_number:
            self.second_phone_number = normalize_phone(self.second_phone_number)
        if self.next_of_kin_phone:
            self.next_of_kin_phone = normalize_phone(self.next_of_kin_phone)
        # Same reason as the phones: a PIN stored as typed ("a012345678z")
        # would be emitted verbatim into the KRA rent roll.
        if self.kra_pin:
            self.kra_pin = normalize_kra_pin(self.kra_pin)
        super().save(*args, **kwargs)

    def __str__(self):
        return f"{self.get_full_name()} ({self.phone_number})"

    def get_full_name(self):
        return f"{self.first_name} {self.last_name}".strip()

    @property
    def is_landlord(self):
        return self.role == self.Role.LANDLORD

    @property
    def is_tenant(self):
        return self.role == self.Role.TENANT

    @property
    def is_caretaker(self):
        return self.role == self.Role.CARETAKER
