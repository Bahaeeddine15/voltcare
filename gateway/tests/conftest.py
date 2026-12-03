import json
import re
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).resolve().parents[2]
CONTRAT_MQTT = PROJECT_ROOT / "docs" / "contrat-mqtt.md"
SECTIONS = {
    "5.1": "boot",
    "5.2": "status",
    "5.3": "session/start",
    "5.4": "session/stop",
    "5.5": "meter",
}


@pytest.fixture(scope="session")
def exemples_contrat():
    texte = CONTRAT_MQTT.read_text(encoding="utf-8")
    exemples = {}
    for numero, type_message in SECTIONS.items():
        section = re.search(
            rf"### {re.escape(numero)} .*?```json\n(.*?)```", texte, re.S
        )
        assert section, f"Exemple JSON introuvable dans le contrat §{numero}"
        exemples[type_message] = json.loads(section.group(1))
    return exemples
