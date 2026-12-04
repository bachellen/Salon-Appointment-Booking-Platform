"""Small helper to read values from AWS Secrets Manager (used only when running on AWS).

The EC2 instance role grants secretsmanager:GetSecretValue on exactly the secrets this
app needs, so no access keys are stored anywhere.
"""
import json
import time

_cache = {}
TTL_SECONDS = 300


def get_secret(arn, force_refresh=False):
    """Return the secret string for `arn`, cached for TTL_SECONDS."""
    now = time.time()
    hit = _cache.get(arn)
    if hit and not force_refresh and now - hit[1] < TTL_SECONDS:
        return hit[0]
    import boto3  # imported lazily so local development does not need AWS libraries loaded

    value = boto3.client("secretsmanager").get_secret_value(SecretId=arn)["SecretString"]
    _cache[arn] = (value, now)
    return value


def get_secret_json(arn, force_refresh=False):
    return json.loads(get_secret(arn, force_refresh))
