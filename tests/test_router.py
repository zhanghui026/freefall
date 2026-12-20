import json
import os
import unittest
from unittest.mock import patch

import httpx

from freefall.config import Config, _app_provider
from freefall.providers import Frame, Message, get_provider
from freefall.safety.egress import is_local


class RouterTests(unittest.IsolatedAsyncioTestCase):
    async def test_router(self):
        cfg = Config(provider="router:auto/gpt-6.3-astra")
        _app_provider(cfg, "router:codex/gpt-6.3-astra", True)
        self.assertEqual(cfg.provider, "router:codex/gpt-6.3-astra")
        self.assertFalse(is_local("provider", cfg.provider, cfg))

        def answer(request):
            self.assertEqual(str(request.url), "http://127.0.0.1:3425/v1/chat/completions")
            self.assertNotIn("authorization", request.headers)
            body = json.loads(request.content)
            self.assertEqual(body["model"], "codex/gpt-6.3-astra")
            self.assertTrue(body["stream"])
            self.assertEqual(body["messages"][0]["content"][0]["type"], "image_url")
            return httpx.Response(200, text='data: {"choices":[{"delta":{"content":"done"}}]}\n\ndata: [DONE]\n\n')

        with patch.dict(os.environ, {"OPENAI_COMPATIBLE_API_KEY": "unrelated", "FREEFALL_ROUTER_FORMAT": "chat", "FREEFALL_ROUTER_BASE_URL": "http://127.0.0.1:3425/v1"}, clear=True):
            provider = get_provider(cfg.provider, cfg)
            async with httpx.AsyncClient(transport=httpx.MockTransport(answer)) as client:
                with patch("freefall.providers._http.client", return_value=client):
                    stream = provider.stream([Message("user", "test")], images=[Frame(b"test", 1, 1, 0)])
                    self.assertEqual([chunk async for chunk in stream], ["done"])

    def test_protocols_require_their_own_key(self):
        from freefall.config import ConfigError
        for fmt in ("responses", "anthropic"):
            with patch.dict(os.environ, {"FREEFALL_ROUTER_BASE_URL": "https://test.invalid/v1",
                                         "FREEFALL_ROUTER_FORMAT": fmt, "OPENAI_API_KEY": "unrelated"}, clear=True):
                with self.assertRaises(ConfigError):
                    get_provider("router:custom", Config())
                os.environ["ROUTER_API_KEY"] = "test"
                p = get_provider("router:custom", Config())
                self.assertEqual(p.name, "router:custom")
                self.assertEqual(p.base_url, "https://test.invalid/v1")
