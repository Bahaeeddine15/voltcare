
"""Train, evaluate and save the VoltCare predictive maintenance model."""

from datetime import date
from pathlib import Path

import joblib
import pandas as pd

from sklearn.ensemble import ExtraTreesClassifier, RandomForestClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (
    accuracy_score,
    classification_report,
    confusion_matrix,
    f1_score,
    precision_score,
    recall_score,
    roc_auc_score,
)
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler


# ============================================================
# CONFIGURATION
# ============================================================

BASE_DIR = Path(__file__).resolve().parent

DATASET_PATH = BASE_DIR / "data" / "dataset_vc90.csv"
MODEL_DIR = BASE_DIR / "modele"
MODEL_PATH = MODEL_DIR / "modele_pannes.joblib"
EVALUATION_PATH = BASE_DIR / "EVALUATION.md"

FEATURES = [
    "age_mois",
    "temperature_moy_24h",
    "temperature_max_24h",
    "temperature_max_1h",
    "tension_moy_24h",
    "energie_24h_kwh",
    "nb_sessions_24h",
    "nb_pannes_30j",
    "jours_depuis_maintenance",
    "nb_mesures_24h",
]

TARGET = "panne_24h"

GAP_HOURS = 24
RANDOM_STATE = 42

# Threshold used for the binary classification metrics.
CLASSIFICATION_THRESHOLD = 0.5

# Risk levels defined by the API contract.
RISK_LOW_MAX = 39
RISK_MEDIUM_MAX = 70


# ============================================================
# DATA LOADING
# ============================================================

def charger_dataset():
    if not DATASET_PATH.exists():
        raise FileNotFoundError(
            f"Dataset introuvable : {DATASET_PATH}"
        )

    df = pd.read_csv(DATASET_PATH)

    required = FEATURES + [TARGET, "date_calcul", "code_borne"]
    missing = set(required) - set(df.columns)

    if missing:
        raise ValueError(f"Colonnes manquantes : {missing}")

    df["date_calcul"] = pd.to_datetime(
        df["date_calcul"],
        utc=True,
        errors="raise",
    )

    if df[required].isnull().any().any():
        raise ValueError("Le dataset contient des valeurs manquantes.")

    if not set(df[TARGET].unique()).issubset({0, 1}):
        raise ValueError("La cible doit contenir uniquement 0 et 1.")

    if df[TARGET].nunique() < 2:
        raise ValueError("Le dataset doit contenir les deux classes 0 et 1.")

    print(f"Dataset chargé : {len(df)} observations")
    print(f"Nombre de bornes : {df['code_borne'].nunique()}")
    print("\nRépartition des classes :")
    print(df[TARGET].value_counts().sort_index())

    return df


# ============================================================
# CHRONOLOGICAL SPLIT
# ============================================================

def separer_donnees(df):
    timestamps = sorted(df["date_calcul"].unique())
    n = len(timestamps)

    train_end = int(n * 0.70)
    val_end = int(n * 0.85)

    if train_end == 0 or val_end >= n:
        raise ValueError("Pas assez de périodes pour séparer les données.")

    gap = pd.Timedelta(hours=GAP_HOURS)

    train_cutoff = timestamps[train_end - 1]
    val_cutoff = timestamps[val_end - 1]

    train_times = [
        t for t in timestamps[:train_end]
        if t <= train_cutoff - gap
    ]

    val_times = [
        t for t in timestamps[train_end:val_end]
        if t <= val_cutoff - gap
    ]

    test_times = timestamps[val_end:]

    train = df[df["date_calcul"].isin(train_times)].copy()
    validation = df[df["date_calcul"].isin(val_times)].copy()
    test = df[df["date_calcul"].isin(test_times)].copy()

    if train.empty or validation.empty or test.empty:
        raise ValueError("Un ensemble est vide après séparation.")

    for nom, ensemble in [
        ("Train", train),
        ("Validation", validation),
        ("Test", test),
    ]:
        if ensemble[TARGET].nunique() < 2:
            raise ValueError(
                f"L'ensemble {nom} ne contient pas les deux classes."
            )

    print("\nSéparation chronologique :")

    for nom, ensemble in [
        ("Train", train),
        ("Validation", validation),
        ("Test", test),
    ]:
        print(
            f"{nom:12} : {len(ensemble)} observations | "
            f"{ensemble['date_calcul'].min()} -> "
            f"{ensemble['date_calcul'].max()}"
        )

    return train, validation, test


# ============================================================
# MODEL DEFINITIONS
# ============================================================

def definir_modeles():
    return {
        "Logistic Regression": Pipeline([
            ("scaler", StandardScaler()),
            ("model", LogisticRegression(
                class_weight="balanced",
                max_iter=2000,
                random_state=RANDOM_STATE,
            )),
        ]),

        "Random Forest": RandomForestClassifier(
            n_estimators=300,
            max_depth=12,
            min_samples_leaf=2,
            class_weight="balanced",
            random_state=RANDOM_STATE,
            n_jobs=-1,
        ),

        "Extra Trees": ExtraTreesClassifier(
            n_estimators=300,
            max_depth=12,
            min_samples_leaf=2,
            class_weight="balanced",
            random_state=RANDOM_STATE,
            n_jobs=-1,
        ),
    }


# ============================================================
# EVALUATION
# ============================================================

def evaluer_modele(nom, modele, X, y, seuil=CLASSIFICATION_THRESHOLD):
    probabilites = modele.predict_proba(X)[:, 1]
    predictions = (probabilites >= seuil).astype(int)

    matrice = confusion_matrix(y, predictions, labels=[0, 1])

    resultats = {
        "modele": nom,
        "accuracy": accuracy_score(y, predictions),
        "precision": precision_score(
            y, predictions, zero_division=0
        ),
        "recall": recall_score(
            y, predictions, zero_division=0
        ),
        "f1": f1_score(
            y, predictions, zero_division=0
        ),
        "roc_auc": roc_auc_score(y, probabilites),
        "matrice": matrice,
        "rapport": classification_report(
            y,
            predictions,
            labels=[0, 1],
            target_names=["Sans panne", "Panne"],
            zero_division=0,
        ),
    }

    return resultats


def afficher_resultats(nom, resultats):
    print(f"\n--- {nom} ---")

    for metric in ["accuracy", "precision", "recall", "f1", "roc_auc"]:
        print(f"{metric}: {resultats[metric]:.4f}")

    print("\nMatrice de confusion :")
    print(resultats["matrice"])

    print("\nRapport de classification :")
    print(resultats["rapport"])


# ============================================================
# LOCAL EXPLANATION
# ============================================================

def calculer_facteurs(modele, observation, baseline, features, top_n=3):
    """
    Estimate local feature influence by replacing one feature at a time
    with its training median and measuring the probability change.

    This is a local sensitivity explanation, not a causal explanation.
    """

    observation = pd.Series(observation)[features]
    probabilite_initiale = modele.predict_proba(
        pd.DataFrame([observation], columns=features)
    )[0, 1]

    influences = []

    for feature in features:
        observation_modifiee = observation.copy()
        observation_modifiee[feature] = baseline[feature]

        probabilite_modifiee = modele.predict_proba(
            pd.DataFrame([observation_modifiee], columns=features)
        )[0, 1]

        influence = abs(
            probabilite_initiale - probabilite_modifiee
        )

        influences.append((feature, influence))

    influences.sort(key=lambda item: item[1], reverse=True)

    return [
        feature
        for feature, influence in influences[:top_n]
        if influence > 0
    ]


# ============================================================
# EVALUATION REPORT
# ============================================================

def generer_evaluation(
    meilleur_nom,
    comparaison,
    resultats_test,
    train,
    validation,
    test,
    version_modele,
):
    lignes = [
        "# Évaluation du modèle de prédiction des pannes VoltCare",
        "",
        f"- **Version du modèle :** `{version_modele}`",
        f"- **Modèle sélectionné :** {meilleur_nom}",
        f"- **Dataset :** `{DATASET_PATH.name}`",
        f"- **Date de génération :** {date.today().isoformat()}",
        "",
        "## 1. Méthode",
        "",
        "Les données sont séparées chronologiquement afin de préserver "
        "l'ordre temporel. Une période d'exclusion de 24 heures est "
        "appliquée entre les ensembles pour limiter le chevauchement "
        "des horizons de prédiction.",
        "",
        "| Ensemble | Observations | Début | Fin |",
        "|---|---:|---|---|",
    ]

    for nom, ensemble in [
        ("Entraînement", train),
        ("Validation", validation),
        ("Test", test),
    ]:
        lignes.append(
            f"| {nom} | {len(ensemble)} | "
            f"{ensemble['date_calcul'].min()} | "
            f"{ensemble['date_calcul'].max()} |"
        )

    lignes.extend([
        "",
        "## 2. Comparaison sur validation",
        "",
        "| Modèle | Accuracy | Précision | Rappel | F1 | ROC AUC |",
        "|---|---:|---:|---:|---:|---:|",
    ])

    for _, row in comparaison.iterrows():
        lignes.append(
            f"| {row['modele']} | {row['accuracy']:.4f} | "
            f"{row['precision']:.4f} | {row['recall']:.4f} | "
            f"{row['f1']:.4f} | {row['roc_auc']:.4f} |"
        )

    lignes.extend([
        "",
        "## 3. Résultats finaux sur le test",
        "",
        f"- **Seuil de classification :** {CLASSIFICATION_THRESHOLD}",
        f"- **Accuracy :** {resultats_test['accuracy']:.4f}",
        f"- **Précision :** {resultats_test['precision']:.4f}",
        f"- **Rappel :** {resultats_test['recall']:.4f}",
        f"- **F1-score :** {resultats_test['f1']:.4f}",
        f"- **ROC AUC :** {resultats_test['roc_auc']:.4f}",
        "",
        "### Matrice de confusion",
        "",
        "Ordre des classes : `Sans panne`, `Panne`.",
        "",
        "```text",
        str(resultats_test["matrice"]),
        "```",
        "",
        "### Rapport de classification",
        "",
        "```text",
        resultats_test["rapport"],
        "```",
        "",
        "## 4. Niveaux de risque de l'API",
        "",
        "| Score sur 100 | Niveau |",
        "|---:|---|",
        "| 0 à 39 | FAIBLE |",
        "| 40 à 70 | MOYEN |",
        "| 71 à 100 | ELEVE |",
        "",
        "Le score de risque est calculé à partir de la probabilité "
        "prédite par le modèle, multipliée par 100. Ces seuils de risque "
        "sont distincts du seuil de classification utilisé pour les "
        "métriques binaires ci-dessus.",
        "",
        "## 5. Facteurs explicatifs",
        "",
        "Les facteurs d'une prédiction sont estimés localement en "
        "remplaçant chaque indicateur, individuellement, par sa médiane "
        "d'entraînement et en mesurant la variation de probabilité. "
        "Les trois indicateurs ayant la plus grande variation sont "
        "retournés. Cette méthode mesure une sensibilité locale et "
        "n'établit pas de lien de causalité.",
        "",
        "## 6. Limites",
        "",
        "Les résultats dépendent de la qualité, du volume et de la "
        "représentativité des données simulées. Un rappel faible signifie "
        "qu'une partie des pannes n'est pas détectée. Les performances "
        "doivent être discutées avec l'équipe et réévaluées sur un "
        "historique plus représentatif avant toute utilisation réelle.",
        "",
    ])

    EVALUATION_PATH.write_text(
        "\n".join(lignes),
        encoding="utf-8",
    )

    print(f"\nRapport généré : {EVALUATION_PATH}")


# ============================================================
# MAIN
# ============================================================

def main():
    df = charger_dataset()

    train, validation, test = separer_donnees(df)

    X_train = train[FEATURES]
    y_train = train[TARGET]

    X_val = validation[FEATURES]
    y_val = validation[TARGET]

    X_test = test[FEATURES]
    y_test = test[TARGET]

    resultats_validation = []
    modeles_entraines = {}

    print("\n========== ENTRAINEMENT ==========")

    for nom, modele in definir_modeles().items():
        print(f"\nEntrainement : {nom}")
        modele.fit(X_train, y_train)

        resultats = evaluer_modele(nom, modele, X_val, y_val)
        resultats_validation.append(resultats)
        modeles_entraines[nom] = modele

        afficher_resultats(nom, resultats)

    comparaison = pd.DataFrame([
        {
            cle: resultat[cle]
            for cle in [
                "modele",
                "accuracy",
                "precision",
                "recall",
                "f1",
                "roc_auc",
            ]
        }
        for resultat in resultats_validation
    ])

    comparaison = comparaison.sort_values(
        "f1",
        ascending=False,
    )

    print("\n========== COMPARAISON VALIDATION ==========")
    print(comparaison.to_string(index=False))

    meilleur_nom = comparaison.iloc[0]["modele"]
    print(f"\nMeilleur modèle : {meilleur_nom}")

    # Refit the selected model on training + validation data.
    X_train_final = pd.concat([X_train, X_val])
    y_train_final = pd.concat([y_train, y_val])

    meilleur_modele = definir_modeles()[meilleur_nom]
    meilleur_modele.fit(X_train_final, y_train_final)

    # Evaluate the final model once on the untouched test set.
    print("\n========== EVALUATION FINALE TEST ==========")

    resultats_test = evaluer_modele(
        meilleur_nom,
        meilleur_modele,
        X_test,
        y_test,
    )

    afficher_resultats("TEST FINAL", resultats_test)

    # Median baseline used by the local explanation function.
    baseline = X_train_final.median()

    # Example of local factors for one observation.
    exemple = X_test.iloc[0]
    facteurs = calculer_facteurs(
        meilleur_modele,
        exemple,
        baseline,
        FEATURES,
    )

    print("\nExemple de facteurs pour une prédiction :")
    print(facteurs)

    # Version format required by the API contract.
    type_modele = "rf" if meilleur_nom == "Random Forest" else (
        "et" if meilleur_nom == "Extra Trees" else "lr"
    )
    version_modele = f"{type_modele}-{date.today().isoformat()}"

    MODEL_DIR.mkdir(parents=True, exist_ok=True)

    joblib.dump(
        {
            "model": meilleur_modele,
            "features": FEATURES,
            "version_modele": version_modele,
            "model_name": meilleur_nom,
            "classification_threshold": CLASSIFICATION_THRESHOLD,
            "risk_thresholds": {
                "faible_max": RISK_LOW_MAX,
                "moyen_max": RISK_MEDIUM_MAX,
            },
            "baseline": baseline.to_dict(),
            "metrics_test": {
                key: value
                for key, value in resultats_test.items()
                if key not in ["matrice", "rapport"]
            },
        },
        MODEL_PATH,
        compress=3,  # ~5x plus petit dans Git, chargement inchangé
    )

    print(f"\nModèle sauvegardé : {MODEL_PATH}")
    print(f"Version : {version_modele}")

    generer_evaluation(
        meilleur_nom,
        comparaison,
        resultats_test,
        train,
        validation,
        test,
        version_modele,
    )


if __name__ == "__main__":
    main()
