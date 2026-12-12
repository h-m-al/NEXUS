"""Create private build-time settings from the team's public client configuration."""
import os
from pathlib import Path
import re


def client_settings(env):
    project, key, database, cloud = (env.get("NEXUS_" + name, "") for name in
        ("FIREBASE_PROJECT_ID", "FIREBASE_WEB_API_KEY", "FIREBASE_DATABASE_URL", "CLOUDINARY_CLOUD"))
    if project or key or database:
        if not re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", project) or not re.fullmatch(r"[A-Za-z0-9_-]{20,128}", key):
            raise ValueError("Supply a valid Firebase project ID and its public client API key together.")
    if database:
        host = re.escape(project) + r"-default-rtdb(?:\.firebaseio\.com|\.[a-z0-9-]+\.firebasedatabase\.app)"
        if not re.fullmatch("https://" + host + "/?", database):
            raise ValueError("Supply the HTTPS RTDB address for the configured project.")
        database = database.replace("https://", "https:/$()/", 1)
    if cloud and not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,62}", cloud):
        raise ValueError("Invalid Cloudinary cloud name.")
    return {"NEXUS_FIREBASE_PROJECT_ID": project, "NEXUS_FIREBASE_WEB_API_KEY": key,
            "NEXUS_FIREBASE_DATABASE_URL": database, "NEXUS_CLOUDINARY_CLOUD": cloud}


if __name__ == "__main__":
    values = client_settings(os.environ)
    path = Path(__file__).resolve().parents[1] / "Configuration/Local.xcconfig"
    with path.open("x", encoding="utf-8") as output:
        output.writelines(f"{field} = {value}\n" for field, value in values.items())
    print("Firebase client configuration prepared." if values["NEXUS_FIREBASE_PROJECT_ID"]
          else "No hosted Firebase project configured. The build will open the local demo landing.")
