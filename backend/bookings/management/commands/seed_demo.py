import os
from datetime import datetime, time, timedelta

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.utils import timezone

from accounts.models import User
from bookings.models import Service, Slot

# Well-known passwords from the README: acceptable only on a developer laptop.
LOCAL_PASSWORDS = {"admin": "Admin@12345", "priya": "Staff@12345", "demo": "Demo@12345"}


class Command(BaseCommand):
    help = ("Create demo users, services and upcoming slots. With DEBUG off (AWS) you must set "
            "SEED_PASSWORD; it becomes the password of all three demo users.")

    def handle(self, *args, **opts):
        seed_password = os.environ.get("SEED_PASSWORD")
        if not settings.DEBUG and not seed_password:
            raise CommandError("Refusing to create users with public demo passwords while DEBUG is off. "
                               "Set SEED_PASSWORD to a strong password of your own.")
        pw = {u: seed_password or p for u, p in LOCAL_PASSWORDS.items()}

        if not User.objects.filter(username="admin").exists():
            User.objects.create_superuser("admin", "admin@example.com", pw["admin"])
        staff, _ = User.objects.get_or_create(username="priya", defaults={"role": "staff", "first_name": "Priya"})
        staff.set_password(pw["priya"]); staff.role = "staff"; staff.save()
        if not User.objects.filter(username="demo").exists():
            User.objects.create_user("demo", "demo@example.com", pw["demo"], first_name="Demo")
        services = [Service.objects.get_or_create(name=n, defaults={"duration_minutes": d, "price": p})[0]
                    for n, d, p in [("Haircut", 30, 300), ("Facial", 60, 800), ("Manicure", 45, 500)]]
        for day in range(1, 4):
            date = timezone.localdate() + timedelta(days=day)
            for hour in range(10, 17):
                service = services[hour % 3]
                start = timezone.make_aware(datetime.combine(date, time(hour)))
                Slot.objects.get_or_create(staff=staff, start=start, defaults={
                    "service": service, "end": start + timedelta(minutes=service.duration_minutes)})
        if seed_password:
            self.stdout.write(self.style.SUCCESS("Seeded. Users admin, priya, demo use SEED_PASSWORD."))
        else:
            self.stdout.write(self.style.SUCCESS(
                "Seeded (local). Logins: admin/Admin@12345, priya/Staff@12345, demo/Demo@12345"))
