"""Per-profile gateway selected by the Mac app. Never borrow a vendor's credentials."""
import os

from ..config import ConfigError, check_base_url
from .anthropic import AnthropicProvider
from .openai_compatible import OpenAICompatibleProvider
from .openai_responses import OpenAIResponses


def create(model, config):
    url = os.environ.get("FREEFALL_ROUTER_BASE_URL", "").rstrip("/")
    check_base_url("router", url)
    fmt = os.environ.get("FREEFALL_ROUTER_FORMAT")
    key = os.environ.get("ROUTER_API_KEY")
    if fmt == "chat":
        return OpenAICompatibleProvider(model, key, url, vendor="router")
    if not key:
        raise ConfigError("This router format requires its own API key")
    if fmt == "responses":
        provider = OpenAIResponses(model, api_key=key, base_url=url)
    elif fmt == "anthropic":
        provider = AnthropicProvider(model, key, url)
    else:
        raise ConfigError("Unknown router format")
    provider.name = "router:" + model
    return provider
