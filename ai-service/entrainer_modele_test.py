
"""Train and evaluate VoltCare predictive maintenance models."""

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
# PATHS AND CONFIGURATION
# ============================================================

BASE_DIR = Path(__file__).resolve().parent

DATASET_PATH = BASE_DIR / "data" / "dataset_vc90.csv"
MODELS_DIR = BASE_DIR / "models"
MODEL_PATH = MODELS_DIR / "modele_pannes.joblib"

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
        errors="raise"
    )

    if df[required].isnull().any().any():
        raise ValueError("Le dataset contient des valeurs manquantes.")

    if not set(df[TARGET].unique()).issubset({0, 1}):
        raise ValueError("La cible doit contenir uniquement 0 et 1.")

    print(f"Dataset chargé : {len(df)} observations")
    print(f"Bornes : {df['code_borne'].nunique()}")
    print("\nRépartition des classes :")
    print(df[TARGET].value_counts())

    return df


# ============================================================
# CHRONOLOGICAL SPLIT
# ============================================================

def separer_donnees(df):

    timestamps = sorted(df["date_calcul"].unique())

    n = len(timestamps)

    train_end = int(n * 0.70)
    val_end = int(n * 0.85)

    gap = pd.Timedelta(hours=GAP_HOURS)

    train_cutoff = timestamps[train_end - 1]
    val_start = timestamps[train_end]
    val_cutoff = timestamps[val_end - 1]
    test_start = timestamps[val_end]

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

    print("\nSéparation chronologique :")
    print(f"Train      : {len(train)} observations")
    print(f"Validation : {len(validation)} observations")
    print(f"Test       : {len(test)} observations")

    print("\nPériodes :")
    print("Train :", train["date_calcul"].min(), "->",
          train["date_calcul"].max())
    print("Validation :", validation["date_calcul"].min(), "->",
          validation["date_calcul"].max())
    print("Test :", test["date_calcul"].min(), "->",
          test["date_calcul"].max())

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
                random_state=RANDOM_STATE
            ))
        ]),

        "Random Forest": RandomForestClassifier(
            n_estimators=300,
            max_depth=12,
            min_samples_leaf=2,
            class_weight="balanced",
            random_state=RANDOM_STATE,
            n_jobs=-1
        ),

        "Extra Trees": ExtraTreesClassifier(
            n_estimators=300,
            max_depth=12,
            min_samples_leaf=2,
            class_weight="balanced",
            random_state=RANDOM_STATE,
            n_jobs=-1
        ),
    }


# ============================================================
# MODEL EVALUATION
# ============================================================

def evaluer_modele(nom, modele, X, y):

    predictions = modele.predict(X)
    probabilites = modele.predict_proba(X)[:, 1]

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
    }

    print(f"\n--- {nom} ---")

    for metric, valeur in resultats.items():
        if metric != "modele":
            print(f"{metric}: {valeur:.4f}")

    print("\nMatrice de confusion :")
    print(confusion_matrix(y, predictions))

    print("\nRapport de classification :")
    print(classification_report(
        y, predictions, zero_division=0
    ))

    return resultats


# ============================================================
# TRAINING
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

    modeles = definir_modeles()

    resultats = []
    modeles_entraines = {}

    print("\n========== ENTRAINEMENT ==========")

    for nom, modele in modeles.items():

        print(f"\nEntrainement : {nom}")

        modele.fit(X_train, y_train)

        resultats.append(
            evaluer_modele(nom, modele, X_val, y_val)
        )

        modeles_entraines[nom] = modele

    comparaison = pd.DataFrame(resultats)
    comparaison = comparaison.sort_values(
        "f1", ascending=False
    )

    print("\n========== COMPARAISON VALIDATION ==========")
    print(comparaison.to_string(index=False))

    meilleur_nom = comparaison.iloc[0]["modele"]

    print(f"\nMeilleur modèle : {meilleur_nom}")

    # Refit using training and validation data.
    X_train_final = pd.concat([X_train, X_val])
    y_train_final = pd.concat([y_train, y_val])

    meilleur_modele = definir_modeles()[meilleur_nom]
    meilleur_modele.fit(X_train_final, y_train_final)

    # Evaluate only once on the final test set.
    print("\n========== EVALUATION FINALE TEST ==========")

    resultats_test = evaluer_modele(
        meilleur_nom,
        meilleur_modele,
        X_test,
        y_test
    )

    MODELS_DIR.mkdir(parents=True, exist_ok=True)

    joblib.dump(
        {
            "model": meilleur_modele,
            "features": FEATURES,
            "threshold": 0.5,
            "model_name": meilleur_nom,
            "metrics_test": resultats_test,
            "version": "1.0",
        },
        MODEL_PATH
    )

    print(f"\nModèle sauvegardé : {MODEL_PATH}")


if __name__ == "__main__":
    main()
