import os
import uvicorn

for folder, filenames in {
    "app": ["main.py", "schemas.py", "__init__.py"],
    "modele": ["modele_pannes.joblib"],
}.items():
    os.makedirs(folder, exist_ok=True)

    for filename in filenames:
        source = folder + "\\" + filename
        destination = os.path.join(folder, filename)

        if os.path.isfile(source):
            os.replace(source, destination)

uvicorn.run(
    "app.main:app",
    host="0.0.0.0",
    port=int(os.environ.get("PORT", "8000"))
)
