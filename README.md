# OpenClaw Cloudron Package

Eigener Build des OpenClaw Cloudron-Pakets, basierend auf dem Paket von Andreas Dueren.
Ermöglicht unabhängige Updates auf neue OpenClaw-Versionen.

## Voraussetzungen

- GitHub-Account mit aktiviertem GitHub Container Registry (ghcr.io)
- Cloudron-Server mit SSH-Zugang
- `cloudron` CLI auf dem Server (ist bei Cloudron standardmäßig installiert)

## Schritt 1: Repository erstellen

1. Gehe auf https://github.com/new
2. Repository-Name: `openclaw-cloudron`
3. Sichtbarkeit: **Public** (damit ghcr.io das Image ohne Token pullen kann)
4. Erstelle das Repository

## Schritt 2: Dateien hochladen

### Option A: Über die GitHub-Weboberfläche
1. Gehe in dein neues Repo
2. Klicke "Add file" → "Upload files"
3. Lade alle Dateien aus diesem Paket hoch
4. **Wichtig:** Der `.github/workflows/` Ordner muss korrekt angelegt werden.
   Am einfachsten per Git CLI (Option B).

### Option B: Per Git CLI
```bash
cd /tmp
git clone https://github.com/Gawrisch/openclaw-cloudron.git
cd openclaw-cloudron

# Alle Dateien aus dem heruntergeladenen Paket hierhin kopieren
# (Dockerfile, CloudronManifest.json, start.sh, .env.example, CHANGELOG,
#  .github/workflows/build.yml)

git add -A
git commit -m "Initial: OpenClaw v2026.4.12 Cloudron package"
git push
```

## Schritt 3: Logo hinzufügen

Du brauchst noch eine `logo.png` im Repo. Extrahiere sie aus dem bestehenden Image:

```bash
sudo docker cp bbeb05d48697:/app/code/logo.png /tmp/logo.png
```

Falls keine `logo.png` im Container existiert, lade das OpenClaw-Logo herunter:

```bash
curl -o logo.png https://raw.githubusercontent.com/openclaw/openclaw/main/ui/public/apple-touch-icon.png
```

Füge die Datei zum Repo hinzu.

## Schritt 4: GitHub Packages Sichtbarkeit einstellen

Nach dem ersten Build:
1. Gehe zu https://github.com/Gawrisch?tab=packages
2. Klicke auf `openclaw-cloudron`
3. Gehe zu "Package settings"
4. Unter "Danger Zone" → "Change visibility" → **Public**

Das ist nötig, damit dein Cloudron-Server das Image ohne Authentifizierung pullen kann.

## Schritt 5: Build starten

### Automatisch per Tag:
```bash
git tag v2026.4.12
git push origin v2026.4.12
```

### Manuell über GitHub Actions:
1. Gehe zu Actions → "Build OpenClaw Cloudron Image"
2. Klicke "Run workflow"
3. Gib die Version ein: `v2026.4.12`
4. Klicke "Run workflow"

Der Build dauert ca. 20-40 Minuten.

## Schritt 6: In Cloudron installieren

### Variante A: Neue Installation
```bash
cloudron install --image ghcr.io/gawrisch/openclaw-cloudron:2026.4.12 \
    --manifest CloudronManifest.json \
    --location openclaw
```

### Variante B: Bestehende App updaten
Finde zunächst den App-Identifier:
```bash
cloudron list
```

Dann update:
```bash
cloudron update --app <deine-openclaw-location> \
    --image ghcr.io/gawrisch/openclaw-cloudron:2026.4.12
```

**Hinweis:** Deine Daten in `/app/data` (API-Keys, Konfiguration, etc.) bleiben beim
Update erhalten.

## Zukünftige Updates

Wenn eine neue OpenClaw-Version erscheint:

1. Im Dockerfile `OPENCLAW_VERSION` anpassen (oder beim Build als Argument übergeben)
2. In `CloudronManifest.json` die `version` und `dockerImage` anpassen
3. Neuen Tag pushen: `git tag v2026.X.Y && git push origin v2026.X.Y`
4. Warten bis der Build fertig ist
5. Auf Cloudron: `cloudron update --app <location> --image ghcr.io/gawrisch/openclaw-cloudron:2026.X.Y`

## Fehlerbehebung

### Build schlägt fehl wegen Speicherplatz
GitHub Actions Runner haben ca. 14 GB freien Speicher. Das Dockerfile enthält einen
Cleanup-Step, aber bei sehr großen Builds kann es knapp werden. In dem Fall den Build
lokal auf dem Server durchführen.

### Image kann nicht gepullt werden
Stelle sicher, dass das Package auf ghcr.io auf **Public** gesetzt ist (siehe Schritt 4).

### App startet nicht nach Update
Prüfe die Logs:
```bash
cloudron logs --app <deine-openclaw-location> -f
```
