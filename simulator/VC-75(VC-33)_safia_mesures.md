# VC-75 (VC-33) — Modèle physique des mesures

## Objectif

Fournir le modèle physique qui produit les mesures d'une borne (énergie,
puissance, tension, courant, température) de façon cohérente, afin que le client
borne puisse émettre des `MeterValues` OCPP toutes les 30 secondes.

Le livrable de ce ticket est `simulator/mesures.py`. Ce module **ne contient
aucune logique réseau** : ni MQTT, ni OCPP, ni gestion de session réseau, ni
statut de panne. Il expose un moteur de simulation purement physique et
déterministe, consommé par `borne.py` (VC-74).

Références : `docs/contrat-mqtt.md` §5.5 (message `meter`), `docs/conception/user-stories.md` US-05, `docs/contrat-api-ia.md` §5.1 (indicateurs alimentés par les mesures).

## Périmètre et responsabilités

| Responsabilité | Ticket | Détail |
|---|---|---|
| Modèle physique et son état interne | **VC-75** | Énergie cumulative, puissance, tension, courant, température, vieillissement, levier de surchauffe |
| Cycle de vie des sessions et événements OCPP | VC-74 (`borne.py`) | StartTransaction / StopTransaction, construction des `MeterValues`, StatusNotification, connexion au CSMS |
| Détection de panne et réparation métier | VC-76 | Franchissement de seuil, passage `Faulted` / `HighTemperature`, pannes aléatoires, réparation |

`mesures.py` est **purement physique** : il subit les décisions de `borne.py`
(démarrage/arrêt de session) et de VC-76 (injection de surchauffe), mais ne
décide d'aucun statut et ne construit aucun message.

### Hors périmètre VC-75

- Conversion vers les measurands OCPP (appartient à `borne.py`).
- Décision `HighTemperature` / `Faulted`, création de ticket, réparation (VC-76).
- Tirage et probabilité des pannes aléatoires (VC-76).
- Publication MQTT, topics, QoS, enveloppe (déjà dans `publisher.py`).

## Interface publique exacte

### `Mesure` — donnée immuable, cinq valeurs physiques

```python
from dataclasses import dataclass

@dataclass(frozen=True)
class Mesure:
    energie_wh: int        # index compteur cumulatif, troncature de la valeur interne (float)
    puissance_w: float     # 1 décimale ; 0.0 si la borne n'est pas en charge
    tension_v: float       # 1 décimale
    courant_a: float       # 2 décimales ; 0.0 si la borne n'est pas en charge
    temperature_c: float   # 1 décimale
```

`Mesure` ne porte ni horodatage, ni `transaction_id`, ni `connecteur_id` : ces
champs sont ajoutés par `borne.py`. La conversion vers `sampled_value` OCPP est
faite par `borne.py` ; aucune table de correspondance OCPP n'est définie dans
`mesures.py`.

### `ModeleMesures` — moteur physique et état

```python
class ModeleMesures:
    def __init__(self, borne: BorneConfig, *, seed: int | None = None) -> None:
        """Crée le moteur pour une borne.

        Chaque instance possède son propre générateur aléatoire
        (random.Random(seed)) ; à seed identique, la suite de mesures est
        strictement reproductible et indépendante des autres instances.
        """

    # --- lecture d'état, sans faire avancer le temps ---
    @property
    def index_energie_wh(self) -> int: ...
        # Valeur courante du compteur cumulatif (Wh, entier). Utilisée par
        # borne.py pour meter_start (StartTransaction) et meter_stop (StopTransaction).

    @property
    def en_charge(self) -> bool: ...
        # True entre demarrer_session() et arreter_session().

    @property
    def temperature_c(self) -> float: ...
        # Température interne courante (1 décimale). Lue par VC-76 pour surveiller
        # une surchauffe ; VC-75 n'en tire aucune conclusion de panne.

    # --- cycle de session, piloté par borne.py ---
    def demarrer_session(self) -> None: ...
        # Passe du repos à la charge. Ne remet jamais le compteur à zéro.

    def arreter_session(self) -> None: ...
        # Repasse au repos : puissance et courant retombent à 0 au pas suivant.

    # --- avance du temps, déterministe ---
    def pas(self, dt_s: float = 30.0) -> Mesure: ...
        # Avance la simulation de dt_s secondes et renvoie l'état physique.
        # Validé avant toute mutation (état inchangé si rejeté) :
        # TypeError si dt_s n'est pas un nombre ; ValueError s'il est nul,
        # négatif, non fini (NaN, inf) ou supérieur à DT_MAX_S.

    # --- levier de surchauffe, pour VC-76 ---
    def injecter_surchauffe(self, intensite_c: float = 35.0) -> None: ...
        # Ajoute intensite_c (°C) à la température d'équilibre visée. La montée
        # est progressive via le modèle thermique, pas un saut instantané.
        # Lève ValueError si intensite_c est négatif ou non fini.

    def arreter_surchauffe(self) -> None: ...
        # Annule le supplément : la température redescend progressivement.
```

### Invariants garantis par l'interface

- `index_energie_wh` et `Mesure.energie_wh` sont la **même** vue entière du
  compteur au même instant.
- Le compteur **ne décroît jamais** et n'augmente que pendant la charge.
- Au repos : `puissance_w == 0.0` et `courant_a == 0.0`.
- `pas()` est déterministe à seed et suite de `dt_s` identiques.
- `ModeleMesures.__init__` valide `borne.puissance_kw` (nombre fini,
  strictement positif) ; `pas()` et `injecter_surchauffe()` valident leurs
  arguments **avant** toute mutation de l'état.

## Hypothèses physiques

Toutes les valeurs ci-dessous sont des **hypothèses de simulation**,
centralisées en constantes de module documentées, et non des exigences du
contrat. Elles pourront être ajustées sans changer l'interface.

| Constante | Valeur initiale | Rôle |
|---|---|---|
| `TENSION_NOMINALE_V` | 230.0 | Tension phase-neutre nominale |
| `TENSION_SIGMA_V` | ≈ 2.0 | Écart-type du bruit de tension (bornée ≈ 220–240 V) |
| `NB_PHASES` | 3 | Modèle triphasé |
| `FACTEUR_PUISSANCE` | 1.0 | cos φ supposé = 1 |
| `T_AMBIANT_C` | 25.0 | Température ambiante globale initiale |
| `TAU_THERMIQUE_S` | ≈ 240 | Constante de temps thermique (modèle 1er ordre) |
| `K_ECHAUFFEMENT_C` | ≈ 35 | Élévation d'équilibre à pleine puissance |
| `COEFF_VIEILLISSEMENT_C_PAR_MOIS` | petit, p. ex. 0.1 | Supplément d'équilibre lié à l'âge de la borne |
| `FACTEUR_CHARGE` | ≈ 0.9–1.0 | Fraction de la puissance max visée pendant la charge |
| `SURCHAUFFE_DEFAUT_C` | 35.0 | Supplément par défaut de `injecter_surchauffe` |
| `DT_MAX_S` | 86400.0 | Garde-fou : durée maximale d'un pas (anti-débordement de l'énergie) |

### Règles de calcul

- **Puissance** : en charge, la puissance vise `FACTEUR_CHARGE × puissance_max_kw × 1000`
  avec un léger bruit gaussien ; au repos elle vaut exactement 0 (aucune rampe
  de descente, pour respecter « 0 si libre » et ne pas accumuler d'énergie après
  l'arrêt). Toujours bornée à `puissance_max_kw × 1000`.
- **Tension** : `N(TENSION_NOMINALE_V, TENSION_SIGMA_V)`, bornée, indépendante de
  la charge.
- **Courant** : dérivé pour garantir la cohérence électrique,
  `courant_a = puissance_w / (NB_PHASES × tension_v)` (cos φ = 1). Calculé sur les
  valeurs non arrondies, puis arrondi à 2 décimales.
- **Énergie** : accumulateur interne en float,
  `energie += puissance_w × dt_s / 3600` ; exposé en entier Wh par **troncature**.
  L'accumulateur float évite la dérive due aux arrondis successifs.
- **Température** : modèle du premier ordre tendant vers un équilibre
  `T_eq = T_AMBIANT_C + K_ECHAUFFEMENT_C × (puissance_w / puissance_max_w)
  + vieillissement + surchauffe`. À chaque pas :
  `T += (T_eq − T) × (1 − exp(−dt_s / TAU_THERMIQUE_S))`. La température **tend
  progressivement** vers l'équilibre ; une croissance strictement monotone à
  chaque pas n'est pas exigée (bruit, variations de puissance).
- **Vieillissement** : `age_mois` déduit de `borne.date_mise_en_service` ; une
  borne plus ancienne a une température d'équilibre plus élevée à puissance égale.

### Cohérence électrique malgré les arrondis

La puissance (1 déc.), la tension (1 déc.) et le courant (2 déc.) sont arrondis
indépendamment. Les tests de cohérence `P ≈ NB_PHASES × U × I` utilisent donc une
**tolérance** couvrant ces arrondis (de l'ordre de quelques watts), et non une
égalité stricte.

## Séquence d'intégration avec `borne.py` (VC-74)

Le compteur d'énergie est unique et détenu par `ModeleMesures`. `borne.py` ne
tient aucun compteur parallèle : il lit l'index au bon moment.

```python
modele = ModeleMesures(borne, seed=...)

# 1. On lit le compteur AVANT d'envoyer la requête OCPP
meter_start = modele.index_energie_wh          # -> StartTransaction.meter_start
# ... borne.py envoie StartTransaction et attend la réponse du CSMS ...

# 2. La physique ne démarre QU'APRÈS acceptation de la transaction
if reponse.id_tag_info["status"] == "Accepted":
    modele.demarrer_session()

# 3. Pendant la recharge, une mesure toutes les 30 s
m = modele.pas(30)                             # -> construit MeterValues(m)
# borne.py mappe m vers les measurands OCPP (table ci-dessous)

# 4. Fin de recharge : on lit le compteur AVANT d'arrêter,
#    sans aucun pas de charge supplémentaire après cette lecture
meter_stop = modele.index_energie_wh           # -> StopTransaction.meter_stop
modele.arreter_session()
```

Le compteur étant figé au repos, `meter_start` lu avant la requête est
identique à l'index au moment de l'acceptation : aucune énergie ne s'accumule
tant que `demarrer_session()` n'a pas été appelé.

`énergie délivrée = meter_stop − meter_start`, cohérente avec la somme des
`energie_wh` publiés pendant la session.

Correspondance OCPP à appliquer **dans `borne.py`** (reprise de `csms.py`) :

| Champ `Mesure` | measurand OCPP | unit |
|---|---|---|
| `energie_wh` | `Energy.Active.Import.Register` | `Wh` |
| `puissance_w` | `Power.Active.Import` | `W` |
| `tension_v` | `Voltage` | `V` |
| `courant_a` | `Current.Import` | `A` |
| `temperature_c` | `Temperature` | `Celsius` |

`borne.py` ajoute `connecteur_id = 1` et `transaction_id` (ou `null` si la borne
est libre).

## Cas de test et critères d'acceptation

Tests unitaires proposés dans `simulator/tests/test_mesures.py` (pytest, sans
broker ni serveur) :

| Test | Vérifie |
|---|---|
| Déterminisme | Deux instances de même `seed` produisent des suites de `pas()` identiques |
| Indépendance | Des `seed` (ou bornes) différents produisent des suites différentes |
| Compteur monotone | Sur une longue série repos + charge, `index_energie_wh` ne décroît jamais |
| Type et troncature | `energie_wh` est un `int`, troncature de l'accumulateur float |
| Repos | `puissance_w == 0`, `courant_a == 0`, compteur figé |
| Charge | `0 < puissance_w ≤ puissance_max (+marge)`, `courant_a > 0` |
| Cohérence électrique | `puissance_w ≈ NB_PHASES × tension_v × courant_a` à tolérance (arrondis) |
| Tension | Reste dans les bornes réalistes (≈ 220–240 V) |
| Thermique | En charge, la température **tend** vers `T_eq` (proche à ε après un temps suffisant), reste bornée ; monotonie stricte non exigée |
| Surchauffe | `injecter_surchauffe(35)` élève `T_eq` d'environ 35 °C, montée progressive (pas de saut au 1er pas) ; `arreter_surchauffe()` fait redescendre |
| Vieillissement | À puissance égale, une borne plus ancienne a une température d'équilibre plus élevée |
| Validation `pas` | `pas(0)`, `pas(-5)`, `pas(nan)`, `pas(inf)` lèvent `ValueError` |
| Validation surchauffe | `injecter_surchauffe` avec valeur négative ou non finie lève `ValueError` |
| Session / compteur | `meter_start` lu avant le 1er `pas`, `meter_stop` après le dernier, aucun pas après la lecture de fin ; `meter_stop − meter_start` cohérent |
| Cohérence 10 min | Sur 20 pas de 30 s, tous les invariants ci-dessus tiennent simultanément |

### Critères d'acceptation

- [ ] `pas(30)` fournit les cinq grandeurs du message `meter` de façon cohérente.
- [ ] L'énergie est cumulative, monotone non décroissante, exposée en entier Wh.
- [ ] La puissance ne dépasse pas la puissance max et vaut 0 au repos.
- [ ] La cohérence `P ≈ 3 × U × I` est respectée à la tolérance d'arrondi près.
- [ ] La température tend progressivement vers l'équilibre ; la surchauffe est injectable et réversible.
- [ ] Le comportement est reproductible à seed identique, avec un RNG propre à chaque instance.
- [ ] Le module ne contient aucune dépendance MQTT, OCPP, session réseau ou statut de panne.

## Points à communiquer à Bahae (VC-74)

- `meter_start` = `index_energie_wh` lu **avant l'envoi** de la requête
  StartTransaction. `demarrer_session()` n'est appelé **qu'après acceptation**
  de la transaction par le CSMS (le compteur reste figé entre les deux, donc
  `meter_start` reste valable).
- `arreter_session()` est appelé au StopTransaction ; `meter_stop` =
  `index_energie_wh` lu **après** le dernier `pas()`, sans aucun pas de charge
  supplémentaire après cette lecture.
- `borne.py` construit les `sampled_value` OCPP à partir de `Mesure` (table de
  correspondance ci-dessus) et ajoute `connecteur_id = 1` et `transaction_id`.
- `borne.py` ne tient aucun compteur d'énergie : il lit toujours
  `index_energie_wh`.

## Points à communiquer au responsable de VC-76

- Les seuls leviers exposés sont `injecter_surchauffe(intensite_c=35.0)` et
  `arreter_surchauffe()` ; `intensite_c` est un **supplément de température
  d'équilibre** (montée progressive), pas un saut instantané.
- VC-75 **ne décide d'aucune panne** : la détection de seuil, le passage
  `Faulted` / `HighTemperature`, la création de ticket et la réparation métier
  appartiennent à VC-76.
- VC-76 peut surveiller la température via la propriété `temperature_c`.
- `arreter_surchauffe()` provoque un retour progressif à la normale (cohérent
  avec une réparation), pas une remise à zéro brutale.
- Le tirage et la probabilité des pannes aléatoires (US-06) relèvent de VC-76,
  pas de `mesures.py`.

## Limites et périmètre

- Modèle destiné à la simulation locale ; valeurs physiques plausibles, non
  métrologiques.
- Un seul connecteur par borne (`connecteur_id = 1`), conforme au contrat MQTT.
- Aucune persistance entre exécutions : l'état vit en mémoire dans l'instance.
- Pas de dépendance à `ocpp`, `paho-mqtt` ou au réseau : le moteur est testable
  seul.
