from django.core.management import call_command
from django.core.management.base import BaseCommand
from django.db import connection

# Any fixed number works; it only has to be the same on every instance.
MIGRATION_LOCK_ID = 727_001


class Command(BaseCommand):
    help = ("Run `migrate` while holding a PostgreSQL advisory lock, so that when the Auto Scaling "
            "group starts two instances at once, only one migrates and the other waits.")

    def handle(self, *args, **opts):
        with connection.cursor() as cur:
            self.stdout.write("Waiting for migration lock...")
            cur.execute("SELECT pg_advisory_lock(%s)", [MIGRATION_LOCK_ID])
            try:
                call_command("migrate", interactive=False)
            finally:
                cur.execute("SELECT pg_advisory_unlock(%s)", [MIGRATION_LOCK_ID])
