# Ernährungstracker: Entwurf

Stand: 24.12.2026 · Status: freigegeben am 26.12.2026

## Ziel und Warum
Eine Seite „Ernährung“, auf der Mahlzeiten als Text erfasst werden und die Kalorien, Eiweiß, Kohlenhydrate und Fett des Tages zeigt.

Annahme (mit dem Entwurf freigegeben): Es geht darum, Ernährung und Bewegung zusammen im Blick zu haben. Schnelles Erfassen ist wichtiger als grammgenaue Werte.

## Vom Nutzer entschieden
- ChatGPT wird über das eigene Abo genutzt („Continue with ChatGPT“).
- Nährwerte stammen aus dem Bundeslebensmittelschlüssel (BLS) 4.0.

## Ansätze
| Ansatz | Abwägung | Ergebnis |
|---|---|---|
| ChatGPT-Abo + BLS | keine Zusatzkosten; Login-Weg in Vorschau, Zulassung privater iOS-Apps nicht ausdrücklich dokumentiert | **gewählt**, vom Nutzer am 24.12.2026 mit der Test-App erprobt („funktioniert“) |
| API-Schlüssel (Claude/OpenAI) | verlässlich, aber extra Kosten | nicht in Version 1 |
| Nur KI auf dem Gerät | kostenlos und privat, aber gröber | nicht in Version 1 |

Claude-Abos dürfen in fremden Apps nicht verwendet werden; Claude ginge nur per API-Schlüssel.

## Verhalten
```
Ernährung                  Heute
1.450 / 2.200 kcal   ██████░░░
Eiweiß 82 g · KH 160 g · Fett 48 g

08:10  Haferflocken, Milch   420 kcal
12:45  Pasta                 680 kcal
       Andere Apps           350 kcal

        [ + Mahlzeit ]
```
- **Position:** direkt nach der Seite mit den Gesundheitsdaten.
- **Erfassen:** Text eingeben → ChatGPT zerlegt ihn in Lebensmittel, Gramm und Suchbegriffe → die App sucht lokal im BLS → ChatGPT wählt aus den Treffern → die App rechnet.
- **Prüfen:** Vor dem Speichern lassen sich Menge und BLS-Eintrag ändern sowie Zeilen löschen und ergänzen. Gespeichert wird erst nach Bestätigung.
- **Ohne ChatGPT** (nicht angemeldet, offline, Limit erreicht): Meldung mit Grund; Lebensmittel von Hand im BLS suchen und Gramm eingeben.
- **Wiederholen:** Mahlzeiten der letzten 30 Tage aus dieser App lassen sich mit einem Tipp in die Prüfansicht übernehmen.
- **Löschen:** nur Mahlzeiten aus dieser App.
- **Ziel:** selbst gesetztes Kalorienziel, anfangs leer (dann ohne Balken). Keine Diätempfehlung.
- **Trainingsanalyse:** erhält zusätzlich die Tagessummen und läuft weiter nur auf dem Gerät.
- **Quellenangabe:** Max Rubner-Institut, BLS 4.0, CC BY 4.0, DOI, Hinweis auf Auszug.

## Technik
- **BLS:** gebündelte Datei mit Code, Name, kcal, Eiweiß, Fett, Kohlenhydraten je 100 g (7.140 Einträge), geladen beim ersten Öffnen. Spuren zählen als 0. Fehlende Werte erscheinen als „?“ und werden nicht gespeichert.
- **KI-Antworten:** festes JSON-Schema. Nur Codes aus der Trefferliste werden akzeptiert; Nährwerte der KI werden nie verwendet.
- **Apple Health:** Mahlzeit als Lebensmittel-Korrelation mit Energie, Eiweiß, Kohlenhydraten und Fett; BLS-Codes und Gramm in den Metadaten. Einzige Ablage für Mahlzeiten. Die Tagessumme kommt aus der Health-Statistik; die Differenz zu eigenen Einträgen steht unter „Andere Apps“. Rechte werden erst beim ersten Öffnen der Seite angefragt, getrennt von der bisherigen Abfrage. Fehlt das Schreibrecht, erklärt die App das und behält die Eingabe.
- **Login:** `ASWebAuthenticationSession` mit Empfänger auf `127.0.0.1` wie in der Test-App. Neu gegenüber dem Test: Tokens im Schlüsselbund (nur dieses Gerät), automatische Erneuerung ohne parallele Anfragen, Signaturprüfung des ID-Tokens, Abmelden mit Widerruf.
- **Datenschutz:** An OpenAI gehen Mahlzeitentext und BLS-Trefferliste, mit `store: false`. Keine Werte aus Apple Health.
- **Code:** eigene Dateien im Ordner `HealthKitManager/Nutrition/`; der Testcode ist Vorlage, wird nicht unverändert übernommen. Texte über `Localizable.xcstrings`.

## Tests
Automatisch: BLS-Einlesen und Suche, Nährwertberechnung mit fehlenden Werten, Login-Rückmeldung (falsche Kennung, Ablehnung), Token-Erneuerung, Antwortstrom, ungültige KI-Codes. Auf dem iPhone: Anmelden, Speichern und Löschen in Apple Health.

## Nicht in Version 1
Barcode, Foto, Wasser, frühere Tage und Wochenverlauf, Claude und API-Schlüssel, Schätzung durch die KI auf dem Gerät.

## Risiken
- OpenAI kann den Login-Weg ändern oder sperren; das Erfassen von Hand bleibt nutzbar.
- Vor einer Veröffentlichung im App Store muss die Zulassung mit OpenAI geklärt werden.
- Mengen sind Schätzungen.
