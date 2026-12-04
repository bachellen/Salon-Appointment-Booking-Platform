from django.http import HttpResponse


class HealthCheckMiddleware:
    """Shallow health check for the load balancer: GET /health -> 200 "ok".

    It runs first in the middleware chain, so it answers before Django validates the
    Host header (the ALB sends the instance IP as Host) and it never touches the database.
    A database outage therefore does not make every instance "unhealthy" at once, which
    would make the Auto Scaling group replace healthy servers for no benefit.
    """

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        if request.path == "/health":
            return HttpResponse("ok", content_type="text/plain")
        return self.get_response(request)
