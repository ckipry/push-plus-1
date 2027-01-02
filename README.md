# Push+1

Liegestütze zählen mit Freunden: jeden Tag einer mehr. Statische Web-App (GitHub Pages) mit Supabase als Datenbank.

- `index.html`, `counter.js` (Kamera unter dem Gesicht), `form.js` (Kamera seitlich, mit Haltung). Das Kamerabild verlässt das Gerät nicht.
- `sw.js`, `manifest.webmanifest`: Home-Bildschirm und Push-Nachrichten.
- `db/`: Datenbank. Tabellen sind nicht direkt erreichbar, nur die `lp_`-Funktionen. Der Schlüssel in `config.js` ist dafür öffentlich gedacht.

Die Gesichtserkennung nutzt [MediaPipe](https://github.com/google-ai-edge/mediapipe) (Apache-2.0).
