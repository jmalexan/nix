"""Fixed-provider requests for installation tokens and review creation."""

import base64
import json
import time
from urllib.error import URLError
from urllib.request import Request, build_opener

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

from .client import NoRedirect


class ProviderError(Exception):
    pass


def encode(value):
    return base64.urlsafe_b64encode(json.dumps(value).encode()).rstrip(b"=")


class Provider:
    def __init__(self, app=None):
        self.app = app
        self.tokens = {}
        if app:
            self.key = serialization.load_pem_private_key(
                app["private_key"].encode(), password=None
            )

    def call(self, url, token, body=None):
        request = Request(
            url,
            headers={
                "Authorization": "Bearer " + token,
                "Accept": "application/json",
                "Content-Type": "application/json",
                "User-Agent": "nasa-git-broker",
            },
            data=json.dumps(body).encode() if body is not None else None,
        )
        try:
            with build_opener(NoRedirect).open(request, timeout=20) as response:
                result = json.loads(response.read(1024 * 1024))
            if not isinstance(result, dict):
                raise ProviderError()
            return result
        except (OSError, URLError, ValueError):
            raise ProviderError() from None

    def github_token(self, path):
        now = int(time.time())
        cached = self.tokens.get(path.lower())
        if cached and cached[0] > now:
            return cached[1]
        unsigned = (
            encode({"alg": "RS256", "typ": "JWT"})
            + b"."
            + encode({"iat": now - 60, "exp": now + 540, "iss": str(self.app["id"])})
        )
        signature = self.key.sign(unsigned, padding.PKCS1v15(), hashes.SHA256())
        signed = (
            unsigned + b"." + base64.urlsafe_b64encode(signature).rstrip(b"=")
        ).decode()
        installation = self.call(
            "https://api.github.com/repos/" + path + "/installation", signed
        )
        if (
            installation.get("account", {}).get("login", "").lower()
            != self.app["owner"].lower()
            or type(installation.get("id")) is not int
        ):
            raise ProviderError()
        token = self.call(
            f"https://api.github.com/app/installations/{installation['id']}/access_tokens",
            signed,
            {
                "repositories": [path.split("/")[1]],
                "permissions": {"contents": "write", "pull_requests": "write"},
            },
        ).get("token")
        if (
            not isinstance(token, str)
            or len(token) < 16
            or any(ord(c) < 33 or ord(c) > 126 for c in token)
        ):
            raise ProviderError()
        # Installation tokens expire after one hour. Use a shorter cache window.
        self.tokens[path.lower()] = (now + 300, token)
        return token
