import pytest

from gateway import config
from gateway.salesforce import ClientSalesforce


@pytest.fixture
def env(monkeypatch):
    monkeypatch.setattr(config, "load_dotenv", lambda *a, **k: None)
    for nom in ("SF_DOMAINE", "SF_CLIENT_ID", "SF_CLIENT_SECRET", "SF_API_VERSION"):
        monkeypatch.delenv(nom, raising=False)
    return monkeypatch


def test_sans_configuration_mode_affichage_seul(env):
    assert config.client_salesforce_depuis_env() is None


def test_configuration_complete(env):
    env.setenv("SF_DOMAINE", "https://voltcare.my.salesforce.com")
    env.setenv("SF_CLIENT_ID", "cle")
    env.setenv("SF_CLIENT_SECRET", "secret")
    assert isinstance(config.client_salesforce_depuis_env(), ClientSalesforce)


def test_configuration_incomplete_refusee(env):
    env.setenv("SF_DOMAINE", "https://voltcare.my.salesforce.com")
    with pytest.raises(RuntimeError, match="incomplète"):
        config.client_salesforce_depuis_env()
