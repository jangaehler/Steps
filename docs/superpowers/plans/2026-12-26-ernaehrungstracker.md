# Ernährungstracker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Seite „Ernährung“: Mahlzeit als Text erfassen, Nährwerte aus dem BLS berechnen, in Apple Health speichern.

**Architecture:** Reine Logik (BLS, Mahlzeit, OAuth-Prüfungen, Antwortstrom) liegt getrennt von Netz, Schlüsselbund, HealthKit und Views und wird direkt getestet. ChatGPT liefert nur Lebensmittel, Gramm und eine Auswahl aus BLS-Treffern; gerechnet wird lokal.

**Tech Stack:** SwiftUI, HealthKit, AuthenticationServices, Network, CryptoKit, Security, Swift Testing. Keine Fremdpakete.

**Spec:** `docs/superpowers/specs/2026-12-24-ernaehrungstracker-design.md`

**Vorlage:** Die erprobte Test-App `/Users/jgaehler/Development/Xcode/ChatGPTLoginTest/ChatGPTLoginTest/` (unten „Vorlage“).

## Global Constraints

- iOS 26.0, Swift-5-Modus, nur iPhone. Neue Dateien unter `HealthKitManager/Nutrition/`, Tests unter `HealthKitManagerTests/`; beide Ordner sind synchronisiert, `project.pbxproj` bleibt unverändert.
- Sichtbare Texte in `Localizable.xcstrings`, immer `de` und `en`, Schlüssel mit Präfix `nutrition_`.
- Nährwerte der KI werden nie verwendet. Nur Codes aus der übergebenen Trefferliste gelten.
- An OpenAI gehen nur Mahlzeitentext und Trefferliste, `store: false`, `stream: true`. Keine Health-Werte.
- Tokens, Codes und Authorize-URLs nie loggen. Schlüsselbund: `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
- Quellenangabe wörtlich: „Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0, CC BY 4.0, DOI 10.25826/Data20251217-134202-0. Auszug.“
- Testbefehl (**TEST**): `xcodebuild test -project HealthKitManager.xcodeproj -scheme HealthKitManager -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' -parallel-testing-enabled NO -only-testing:HealthKitManagerTests/<Suite>`; erwartet `** TEST SUCCEEDED **`.
- Commits auf `update2026`, kein Push.

## Review Focus

1. Gramm als „12,5“, leer, 0, negativ oder über 5000: Komma gilt, Ungültiges sperrt das Speichern (Task 1).
2. Anmeldefenster abgebrochen oder Zugriff abgelehnt: kein Dauerladen, sofort neuer Versuch möglich (Task 3).
3. Zugriff in ChatGPT widerrufen: App meldet ab, eingegebener Text bleibt erhalten (Tasks 3, 5).
4. Doppeltes Tippen auf „Speichern“: genau eine Mahlzeit (Task 5).
5. App bleibt über Mitternacht offen: „Heute“ zeigt nach Rückkehr den neuen Tag (Task 5).

---

### Task 1: BLS und Nährwertberechnung

**Files:**
- Create: `HealthKitManager/Nutrition/bls.tsv` (Kopie aus der Vorlage), `HealthKitManager/Nutrition/BLS.swift`, `HealthKitManager/Nutrition/Meal.swift`, `Tools/bls_extract.py` (liegt bereits im Ordner; Kommentar mit Bezugsquelle `https://www.blsdb.de/download`)
- Test: `HealthKitManagerTests/BLSTests.swift`

**Interfaces – Produces:**
```swift
struct Food: Identifiable, Equatable { let id, name: String; let kcal, protein, fat, carbs: Double?; let tokens: [String] }
final class BLS { static let shared: BLS  // lazy aus dem Bundle
  init(tsv: String); let foods: [Food]; subscript(id: String) -> Food? { get }
  func search(_ query: String, limit: Int = 25) -> [Food]; func search(_ queries: [String]) -> [Food] }
struct MealItem: Identifiable, Equatable { let id: UUID; var label: String; var grams: Double; var food: Food? }
struct Nutrients: Equatable { var kcal, protein, carbs, fat: Double? ; init(items: [MealItem]) }
enum Grams { static func parse(_ text: String, locale: Locale) -> Double? }   // gültig: 0 < x <= 5000
```

- [ ] **Step 1: Tests schreiben**
```swift
@Test func bundledDataIsComplete() { #expect(BLS.shared.foods.count == 7140); #expect(BLS.shared["E111100"]?.kcal == 135) }
@Test(arguments: [("Haferflocken","Hafer Flocken"), ("Hühnerei gekocht","Hühnerei gekocht"), ("Apfel roh","Apfel roh"), ("huhnerei roh","Hühnerei roh")])
func bestHit(query: String, name: String) { #expect(BLS.shared.search(query).first?.name == name) }
@Test func multiSearchHasNoDuplicates() // ["Nudeln gekocht","Teigwaren gekocht"]: enthält "Teigwaren eifrei, gekocht", IDs eindeutig
@Test func emptyQueryFindsNothing() { #expect(BLS.shared.search(" ,").isEmpty) }
@Test func nutrientsScaleWithGrams() // 200 g E111100 -> kcal 270, protein 26.35 (Toleranz 0.01)
@Test func missingValueMakesTotalUnknown() // Food mit kcal nil + Food mit kcal 100: kcal nil, protein weiterhin Summe
@Test func itemWithoutFoodMakesTotalsUnknown()
@Test func gramsParsing() // de_DE: "12,5"->12.5; "", "abc", "0", "-3", "5001" -> nil; "5000" -> 5000
```
- [ ] **Step 2:** TEST `BLSTests` → scheitert (Typen fehlen).
- [ ] **Step 3:** `BLS.swift` aus der Vorlage übernehmen (Suche samt zusammengesetzter Wortpaare unverändert), `Meal.swift` nach Signaturen.
- [ ] **Step 4:** TEST `BLSTests` → erfolgreich.
- [ ] **Step 5:** Commit `Add BLS food data, search and nutrient calculation`.

### Task 2: Mahlzeit durch ChatGPT auswerten

**Files:** Create `HealthKitManager/Nutrition/ChatGPTClient.swift`, `HealthKitManager/Nutrition/MealAnalyzer.swift`; Test `HealthKitManagerTests/MealAnalyzerTests.swift`

**Interfaces – Consumes:** `BLS`, `MealItem`. **Produces:**
```swift
enum NutritionError: Error, Equatable { case signedOut, planNotAllowed, usageLimit, offline, noFoodFound, invalidAnswer, cancelled, service(Int) }
struct ResponseStream { mutating func feed(_ line: String) throws -> Bool; func result() throws -> String }
protocol JSONModel { func ask(instructions: String, input: String, schema: [String: Any]) async throws -> Data }
final class ChatGPTClient: JSONModel { init(session: URLSession = .shared, accessToken: @escaping () async throws -> String)
  static func error(status: Int, body: Data) -> NutritionError }
struct MealAnalyzer { init(model: JSONModel, bls: BLS = .shared); func analyze(_ text: String) async throws -> [MealItem] }
```
Modell: erster Eintrag aus `/v1/models` mit `visibility == "list"`, je App-Start zwischengespeichert. Prompts und Schemas aus `App.swift` der Vorlage.

- [ ] **Step 1: Tests schreiben** (JSONModel-Attrappe mit zwei festen Antworten)
```swift
@Test func usesOnlyOfferedCodes()      // Auswahl "ZZZ" -> food == nil, Gramm und Label bleiben
@Test func mapsItemsInOrder()          // "Ei"/120 g/erster Treffer aus search und "Brot"/50 g
@Test func countMismatchIsInvalid()    // 2 Lebensmittel, 1 Code -> .invalidAnswer
@Test func emptyItemsIsNoFood()        // -> .noFoodFound, zweite Anfrage unterbleibt
@Test func invalidGramsAreClamped()    // -5 -> 0 und 99999 -> 5000 (0 sperrt später das Speichern)
@Test func promptContainsOnlyMealAndCandidates() // aufgezeichnete Eingaben: Mahlzeitentext, Codes; sonst nichts
@Test func streamNeedsCompletedEvent() // nur delta -> .invalidAnswer; delta+completed -> Text
@Test func streamLimitError()          // response.failed mit subscription_sharing_usage_limit_exceeded -> .usageLimit
@Test func statusMapping()             // 401 -> .signedOut, 429 -> .usageLimit, 403 -> .planNotAllowed, 500 -> .service(500)
```
- [ ] **Step 2:** TEST `MealAnalyzerTests` → scheitert.
- [ ] **Step 3:** Implementieren; `URLError.notConnectedToInternet` und `.networkConnectionLost` → `.offline`.
- [ ] **Step 4:** TEST → erfolgreich.
- [ ] **Step 5:** Commit `Add ChatGPT meal analysis`.

### Task 3: ChatGPT-Anmeldung

**Files:** Create `HealthKitManager/Nutrition/Loopback.swift` (Vorlage), `HealthKitManager/Nutrition/OAuth.swift`, `HealthKitManager/Nutrition/ChatGPTAccount.swift`, `HealthKitManager/Nutrition/KeychainStore.swift`; Test `HealthKitManagerTests/ChatGPTAccountTests.swift`

**Interfaces – Consumes:** `NutritionError`. **Produces:**
```swift
struct Credentials: Codable, Equatable { var clientID, subject, email, idToken, accessToken, refreshToken: String; var expiresAt: Date }
protocol CredentialStore { func load() -> Credentials?; func save(_ c: Credentials) throws; func clear() }
enum OAuth {
  static func authorizeURL(clientID: String?, hostID: String, idTokenHint: String?, state: String, nonce: String, verifier: String) -> URL
  static func parseCallback(_ url: URLComponents, state: String, savedClientID: String?) throws -> (code: String, clientID: String)
  static func verify(idToken: String, jwks: Data, clientID: String, nonce: String, now: Date) throws -> (subject: String, email: String) }
@MainActor final class ChatGPTAccount: NSObject, ObservableObject { @Published private(set) var email: String?
  init(store: CredentialStore, session: URLSession = .shared); var isSignedIn: Bool { get }
  func signIn() async throws; func accessToken() async throws -> String
  func signOut() async -> Bool   // false: Widerruf nicht bestätigt
  func returnedFromBackground() }
```
Festwerte: Authorize `https://auth.openai.com/api/accounts/authorize`, Token `…/api/accounts/oauth/token`, Widerruf aus `https://auth.openai.com/.well-known/openid-configuration`, JWKS `https://auth.openai.com/.well-known/jwks.json`, Resource `https://api.openai.com/v1`, Scopes und Rückadresse wie Vorlage, `agent_name_hint` = `HealthKitManager` nur bei Erstanmeldung. Signatur: nur RS256, Schlüssel per `kid`, `SecKeyVerifySignature`. `hostID` und `clientID` überleben das Abmelden (UserDefaults). Erneuerung ab 5 Minuten vor Ablauf ohne `scope`.

- [ ] **Step 1: Tests schreiben** (URLProtocol-Attrappe; RSA-Testschlüssel zur Laufzeit)
```swift
@Test func firstLoginURL()       // client_id=dynamic_agent_client, agent_name_hint vorhanden, redirect 127.0.0.1:1455/auth/callback, S256
@Test func returningLoginURL()   // gespeicherte client_id, id_token_hint, kein agent_name_hint
@Test func callbackChecks()      // falscher state -> wirft; error=access_denied -> .cancelled; andere client_id -> wirft; "a%2Bb" -> "a+b"
@Test func idTokenChecks()       // gültig -> subject; falsche Signatur, alg none, aud, iss, nonce, abgelaufen -> wirft
@Test func concurrentRefreshHappensOnce()   // 5 parallele accessToken() -> 1 Anfrage, alle neuer Token, neuer refreshToken gespeichert
@Test func revokedRefreshSignsOut()         // invalid_grant -> .signedOut, store leer
@Test func networkErrorKeepsCredentials()   // offline -> .offline, store unverändert
@Test func signOutClearsEvenIfRevokeFails() // 500 -> false, store leer, clientID bleibt
@Test func loopbackRestartsOnSamePort()     // start, start, Anfrage -> 200, onCallback einmal
@Test func cancelledLoginCanRestart()       // Abbruch -> .cancelled, zweiter signIn startet den Empfänger erneut
```
Für den letzten Test nimmt `ChatGPTAccount` das Anmeldefenster als internen Closure-Parameter `present: ((URL) async throws -> Void)? = nil` im `init` entgegen; `nil` nutzt `ASWebAuthenticationSession`.
- [ ] **Step 2:** TEST `ChatGPTAccountTests` → scheitert.
- [ ] **Step 3:** Implementieren. Parallele Erneuerung über einen gemeinsam erwarteten `Task`. Fehlt der Scope `chatgpt.tokens.use.direct` → `.planNotAllowed`, nichts speichern. Weicht `subject` bei erneuter Anmeldung ab → alte Zugangsdaten behalten, Fehler.
- [ ] **Step 4:** TEST → erfolgreich.
- [ ] **Step 5:** Commit `Add ChatGPT sign-in with keychain storage`.

### Task 4: Apple Health

**Files:** Create `HealthKitManager/Nutrition/NutritionStore.swift`; Test `HealthKitManagerTests/NutritionStoreTests.swift`

**Interfaces – Consumes:** `MealItem`, `Nutrients`, `BLS`. **Produces:**
```swift
struct LoggedMeal: Identifiable { let id: UUID; let date: Date; let title: String; let nutrients: Nutrients; let items: [MealItem] }
struct NutritionDay { var totals: Nutrients; var meals: [LoggedMeal]; var otherKcal: Double }
protocol NutritionStoring { func authorize() async throws; var canWrite: Bool { get }
  func day(_ date: Date) async throws -> NutritionDay; func recent(days: Int) async throws -> [LoggedMeal]
  func save(_ items: [MealItem], title: String, date: Date) async throws; func delete(_ id: UUID) async throws }
final class NutritionStore: NutritionStoring { init(store: HKHealthStore = .init(), bls: BLS = .shared)
  static func correlation(items: [MealItem], title: String, date: Date) -> HKCorrelation?
  static func meal(from: HKCorrelation, bls: BLS) -> LoggedMeal?
  static func otherKcal(total: Double, own: [LoggedMeal]) -> Double }
```
Typen: `dietaryEnergyConsumed` (kcal), `dietaryProtein`, `dietaryCarbohydrates`, `dietaryFatTotal` (g). Metadaten: `HKMetadataKeyFoodType` = Titel, `NutritionItems` = JSON-String `[{"code","label","grams"}]`.

- [ ] **Step 1: Tests schreiben**
```swift
@Test func correlationRoundTrip()     // Titel, Datum, Codes, Gramm, Nährwerte bleiben erhalten
@Test func unknownNutrientIsNotSaved()// kcal nil -> 3 Samples, keine Energie
@Test func nothingKnownGivesNil()
@Test func brokenMetadataStillShowsMeal() // ungültiges JSON -> Mahlzeit mit items == []
@Test func otherAppsDifference()      // 1000 gesamt, 650 eigen -> 350; 650/650.3 -> 0
```
- [ ] **Step 2:** TEST `NutritionStoreTests` → scheitert.
- [ ] **Step 3:** Implementieren. Rechte nur für die vier Mengentypen anfragen (Korrelationstypen lösen eine Ausnahme aus). Tagessumme per `HKStatisticsQuery`, `.cumulativeSum`, `.strictStartDate`; „keine Daten“ gilt als 0. Beim Löschen Korrelation **und** enthaltene Samples löschen, nur bei `HKSource.default()`.
- [ ] **Step 4:** TEST → erfolgreich.
- [ ] **Step 5:** Commit `Store meals in Apple Health`.

### Task 5: Seite „Ernährung“

**Files:** Create `HealthKitManager/Nutrition/NutritionViewModel.swift`, `HealthKitManager/Nutrition/NutritionView.swift`, `HealthKitManager/Nutrition/MealEditorView.swift` (Eingabe, Prüfen, BLS-Suche), `HealthKitManager/Nutrition/NutritionSettingsView.swift`; Modify `HealthKitManager/ContentView.swift` (Seite vor `TrainingAnalysisView`), `Localizable.xcstrings`; Test `HealthKitManagerTests/NutritionViewModelTests.swift`

**Interfaces – Consumes:** alles oben. **Produces:**
```swift
@MainActor final class NutritionViewModel: ObservableObject {
  init(store: NutritionStoring, analyze: @escaping (String) async throws -> [MealItem], now: @escaping () -> Date = Date.init)
  @Published var text: String; @Published var draft: [MealItem]; @Published private(set) var day: NutritionDay?
  @Published private(set) var error: NutritionError?; @Published private(set) var isBusy: Bool
  var canSave: Bool { get }  // nicht leer, jede Zeile mit food und 0 < Gramm <= 5000, store.canWrite
  func open() async; func refresh() async; func analyzeText() async; func reuse(_ meal: LoggedMeal); func save() async -> Bool; func delete(_ meal: LoggedMeal) async }
```

- [ ] **Step 1: Tests schreiben** (NutritionStoring-Attrappe)
```swift
@Test func doubleSaveStoresOnce()       // zwei parallele save() -> 1 Aufruf
@Test func failedAnalysisKeepsText()    // .signedOut -> text unverändert, error gesetzt, isBusy false
@Test func failedSaveKeepsDraft()
@Test func savedMealClearsDraftAndReloads()
@Test func cannotSaveIncompleteDraft()  // food nil; Gramm 0; keine Schreibrechte
@Test func refreshUsesNewDayAfterMidnight() // now springt auf Folgetag -> store.day mit neuem Datum
@Test func reuseCreatesNewDraft()       // gleiche Codes und Gramm, neue Zeilen-IDs
```
- [ ] **Step 2:** TEST `NutritionViewModelTests` → scheitert.
- [ ] **Step 3:** ViewModel implementieren; TEST → erfolgreich.
- [ ] **Step 4: Views bauen.** Aufbau nach der Skizze im Entwurf, Felder mit `Color.fieldBackground` und Eckenradius 10, Seite in `ScrollView`. „+ Mahlzeit“ und Zahnrad öffnen Sheets. Rechteabfrage erst in `open()` beim Erscheinen der Seite. Kalorienziel: `@AppStorage("nutritionGoalKcal") var goal = 0`; bei 0 kein Balken. Unbekannte Werte „?“. Einstellungen: Ziel, „Continue with ChatGPT“ bzw. E-Mail mit Abmelden, Link `https://chatgpt.com/settings/usage`, Datenschutzhinweis, Quellenangabe. Bei jedem Fehler Text plus Knopf „Von Hand suchen“. Bei Rückkehr in den Vordergrund `refresh()` und `returnedFromBackground()`.
- [ ] **Step 5:** Alle Unit-Tests (`-only-testing:HealthKitManagerTests`) → erfolgreich. App im Simulator starten: Seite, Handsuche, Speichern und Löschen per Screenshot belegen; `de` und `en` prüfen.
- [ ] **Step 6:** Commit `Add nutrition page`.

### Task 6: Trainingsanalyse und Dokumentation

**Files:** Modify `HealthKitManager/TrainingAnalysisView.swift`, `Localizable.xcstrings`, `.github/copilot-instructions.md`; Test `HealthKitManagerTests/TrainingAnalysisTests.swift`

**Interfaces – Consumes:** `NutritionStoring.day(_:)`. **Produces:** `enum NutritionSummary { static func promptLine(_ day: NutritionDay?) -> String? }`

- [ ] **Step 1: Tests schreiben**
```swift
@Test func lineContainsTotals()   // 1450 kcal, 82/160/48 g -> alle vier Zahlen enthalten
@Test func noMealsGivesNil()      // nil, oder kcal 0 ohne Mahlzeiten -> nil
@Test func unknownValuesAreOmitted() // protein nil -> kein Eiweiß, kein "0 g"
```
- [ ] **Step 2:** TEST `TrainingAnalysisTests` → scheitert.
- [ ] **Step 3:** Implementieren; Zeile an den bestehenden Prompt anhängen. Analyse löst keine eigene Rechteabfrage aus: Schlägt das Lesen fehl, läuft sie wie bisher ohne Ernährung. Anweisung ergänzen: keine Diätempfehlung. `copilot-instructions.md`: Ordner `Nutrition/` beschreiben, Habit-Kalender-Verweise entfernen.
- [ ] **Step 4:** Alle Unit-Tests → erfolgreich; Release-Build für `generic/platform=iOS` mit `CODE_SIGNING_ALLOWED=NO` → `** BUILD SUCCEEDED **`.
- [ ] **Step 5:** Commit `Include nutrition in training analysis`.

### Abnahme auf dem iPhone (Nutzer)
Anmelden → Mahlzeit erfassen und speichern → in Apple Health sichtbar → löschen, dort ebenfalls weg → App neu starten, weiterhin angemeldet → Flugmodus: Handsuche funktioniert → abmelden.
