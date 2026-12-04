"""PostgreSQL backend that takes its username and password from the RDS-managed secret.

RDS stores the master password in Secrets Manager and rotates it (every 7 days by default).
Reading the secret only once at boot would break the app after the first rotation, so this
backend reads it (cached for 5 minutes) each time Django opens a new connection, and if the
login fails it refreshes the secret once and retries.
"""
from django.db.backends.postgresql import base

from config.secrets import get_secret_json


class DatabaseWrapper(base.DatabaseWrapper):
    def _apply_credentials(self, params, force_refresh=False):
        creds = get_secret_json(self.settings_dict["SECRET_ARN"], force_refresh)
        params["user"] = creds["username"]
        params["password"] = creds["password"]
        return params

    def get_connection_params(self):
        return self._apply_credentials(super().get_connection_params())

    def get_new_connection(self, conn_params):
        try:
            return super().get_new_connection(conn_params)
        except base.Database.OperationalError:
            # Password may have just been rotated: fetch the latest value and retry once.
            return super().get_new_connection(self._apply_credentials(dict(conn_params), True))
