from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED

root = Path(".")
output = Path("../ai-service-deploy.zip")

with ZipFile(output, "w", ZIP_DEFLATED) as archive:
    for folder in ["app", "modele"]:
        for file in (root / folder).rglob("*"):
            if file.is_file() and "__pycache__" not in file.parts and file.suffix != ".pyc":
                archive.write(file, file.as_posix())

    for filename in ["requirements.txt", "startup.py"]:
        archive.write(root / filename, filename)

print(f"ZIP créé : {output.resolve()}")
print("\nContenu du ZIP :")
with ZipFile(output) as archive:
    for name in archive.namelist():
        print(name)
