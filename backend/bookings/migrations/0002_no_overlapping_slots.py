import django.contrib.postgres.constraints
import django.contrib.postgres.fields.ranges
from django.contrib.postgres.operations import BtreeGistExtension
from django.db import migrations

import bookings.models


class Migration(migrations.Migration):
    """Enable btree_gist and forbid overlapping slots for the same staff member at database level."""

    dependencies = [
        ("bookings", "0001_initial"),
    ]

    operations = [
        # CREATE EXTENSION IF NOT EXISTS btree_gist (allowed for the RDS master user).
        BtreeGistExtension(),
        migrations.AddConstraint(
            model_name="slot",
            constraint=django.contrib.postgres.constraints.ExclusionConstraint(
                expressions=[
                    ("staff", "="),
                    (bookings.models.TsTzRange("start", "end", django.contrib.postgres.fields.ranges.RangeBoundary()), "&&"),
                ],
                name="no_overlapping_slots_per_staff",
            ),
        ),
    ]
