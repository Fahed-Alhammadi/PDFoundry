"""What the app keeps, before and after an update. The smoke tests run it between the version before and the new one:
  smoke-data.py change <data folder>   changes a setting, as Settings does, and adds a document
  smoke-data.py check <data folder>    fails when either of them, or the welcome guide, is gone
"""
import json
import pathlib
import sys

action, folder = sys.argv[1], pathlib.Path(sys.argv[2])
settings = folder / "settings.json"
kept = folder / "Documents" / "Kept over the update.pdf"
guide = folder / "Documents" / "Welcome to PDFoundry.pdf"

if action == "change":
    values = json.loads(settings.read_text(encoding="utf-8"))
    values["appearance"] = "dark"
    settings.write_text(json.dumps(values), encoding="utf-8")
    kept.write_bytes(guide.read_bytes())
    print("changed a setting and added a document with the version before")
elif action == "check":
    appearance = json.loads(settings.read_text(encoding="utf-8")).get("appearance")
    problems = [f"the appearance is {appearance}, not dark"] if appearance != "dark" else []
    problems += [f"{file.name} is gone" for file in (kept, guide) if not file.is_file() or not file.stat().st_size]
    if problems:
        sys.exit("; ".join(problems))
    print("the setting and the documents of the version before are still there")
else:
    sys.exit(f"unknown: {action}")
