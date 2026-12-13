# iWolfAnalyticsKIT — Remote Config

Servicio independiente de Analytics para consumir la configuración publicada de una aplicación. No necesita configurar Analytics ni registra eventos de Analytics por cada fetch.

## Configuración

```swift
import Foundation
import iWolfAnalyticsKIT

try await iWolfRemoteConfig.shared.configure(
    IWRemoteConfigConfiguration(
        baseURL: URL(string: "https://api.iwolfstudios.io")!,
        appKey: Bundle.main.bundleIdentifier ?? "",
        fetchInterval: 40 * 60
    )
)
```

`configure` es idempotente tras una inicialización correcta. Valida app key no vacía y URL HTTP/HTTPS con host, prepara almacenamiento, carga caché e inicia el fetch en segundo plano. No espera a la red. Una configuración posterior no cambia el entorno del singleton.

| Intervalo | DEBUG | RELEASE |
| --- | --- | --- |
| Mínimo | 60 s | 300 s |
| Default | 2400 s | 2400 s |
| Máximo | 10800 s | 10800 s |
| Jitter | No | ±5 % |

Los intervalos finitos se limitan al rango; los no finitos usan el default. En RELEASE se elige un factor nuevo por ciclo: 38–42 minutos para el default, limitado al rango permitido. El jitter depende de la build, no del host. El fetch inicial y manual no tienen jitter. Retry-After puede extender la espera más allá del máximo periódico.

## Lectura tipada

```swift
let minBuild = IWRemoteConfigKey(name: "MIN_BUILD", defaultValue: 1)
let csv = IWRemoteConfigKey(name: "CSV_EXPORT_ENABLED", defaultValue: true)
let minimum = await iWolfRemoteConfig.shared.value(for: minBuild)
let enabled = await iWolfRemoteConfig.shared.value(for: csv)
```

| Tipo de servidor | Tipo Swift |
| --- | --- |
| boolean | Bool |
| integer | Int (±9_007_199_254_740_991) |
| double | Double |
| string | String |
| json | Data o modelo Decodable & Sendable mediante decodeJSON |

Una clave inexistente, eliminada o incompatible devuelve el default. Antes de configurar también se devuelve el default. No se realiza una petición al leer. El SDK no conoce las claves de cada aplicación.

```swift
struct ExportOptions: Decodable, Sendable {
    let includeHeaders: Bool
    let separator: String
}

let optionsKey = IWRemoteConfigKey(
    name: "EXPORT_OPTIONS",
    defaultValue: ExportOptions(includeHeaders: true, separator: ",")
)
let options = await iWolfRemoteConfig.shared.decodeJSON(for: optionsKey)
```

JSON admite objetos y arrays, incluyendo valores anidados; no admite un escalar como raíz del parámetro json. Si falla la decodificación del modelo se devuelve su default. Las claves nuevas deben seguir la convención UPPER_SNAKE_CASE del backend; el SDK no aplica esa expresión regular al decodificar.

## Snapshots inmutables y claves tipadas

`currentSnapshot()` es interno. La API pública `resolveUpdate(keys:changes:lastAppliedVersion:)` captura en una sola entrada al actor una versión y su diccionario de valores y determina qué claves debe aplicar el consumidor. El resultado público `IWRemoteConfigSnapshot` es Sendable, con versión pública y valores privados. No expone ETag, fecha ni formato de almacenamiento. Su inicializador es interno.

```swift
enum MyAppKey: String, CaseIterable, Sendable {
    case minBuild = "MIN_BUILD"
    case csvExportEnabled = "CSV_EXPORT_ENABLED"
}

extension IWRemoteConfigKey where T == Int {
    static var minBuild: Self {
        .init(name: MyAppKey.minBuild, defaultValue: 1)
    }
}

extension IWRemoteConfigKey where T == Bool {
    static var csvExportEnabled: Self {
        .init(name: MyAppKey.csvExportEnabled, defaultValue: true)
    }
}

if let update = await iWolfRemoteConfig.shared.resolveUpdate(
    keys: MyAppKey.allCases,
    changes: nil,
    lastAppliedVersion: nil
) {
    let minimum = update.snapshot.value(for: .minBuild)
    let enabled = update.snapshot.value(for: .csvExportEnabled)
    let version = update.snapshot.version
    // Apply values and retain version.
}
```

El inicializador de IWRemoteConfigKey acepta String o RawRepresentable con RawValue == String. Las extensiones por tipo son una decisión de la aplicación, no un catálogo de claves del SDK. Para JSON se utiliza `snapshot.decodeJSON(for:)` con la misma clave tipada que en el actor.

**Motivo:** dos lecturas independientes con await pueden observar versiones distintas si un fetch termina entre ambas. El snapshot evita esa mezcla: después de capturarlo no hay más suspensiones para leer valores. Una actualización posterior no modifica el snapshot anterior. Swift Dictionary y Data usan semántica de valor y copy-on-write; no se necesita una copia profunda explícita ni una consulta HTTP o de disco por lectura.

El actor delega sus getters al mismo modelo público, de modo que defaults y decodificación no divergen. Sin configuración o sin caché/respuesta se obtiene versión 0 y valores vacíos, no nil. Los defaults pertenecen a la clave y se resuelven al leer. Un snapshot es una vista coherente de un instante, no una suscripción ni una garantía de frescura.

## Resolución de actualizaciones

`resolveUpdate(keys:changes:lastAppliedVersion:)` devuelve `(snapshot: IWRemoteConfigSnapshot, keys: [Key])?`. `Key` debe conformar a `RawRepresentable & Sendable` con `RawValue == String`. El consumidor pasa todas sus claves conocidas, la notificación recibida (o nil) y la última versión aplicada (nil al arrancar).

| Situación | Resultado |
| --- | --- |
| Versión actual igual a la última aplicada | nil |
| Continuidad exacta: previousVersion coincide con la última aplicada y version con la actual | Solo claves afectadas, incluidas eliminaciones |
| Continuidad exacta sin claves relevantes | nil |
| Inicio, ausencia de cambios o versiones no coincidentes | Todas las claves solicitadas |

La selección de claves y el snapshot corresponden a la misma operación aislada, sin await intermedio. Aplicar las claves devueltas y guardar `snapshot.version` después de aplicar los valores. Si devuelve nil, conservar la última versión aplicada. Un salto posterior puede requerir una actualización completa aunque las notificaciones intermedias solo afectasen a claves desconocidas. La versión 0 permite aplicar defaults en el arranque sin caché.

## Observación de cambios

```swift
enum ConfigKey: String {
    case csvExportEnabled = "CSV_EXPORT_ENABLED"
}

let observation = Task {
    let stream = await iWolfRemoteConfig.shared.observeChanges()
    for await changes in stream {
        if changes.contains(ConfigKey.csvExportEnabled) {
            let enabled = await iWolfRemoteConfig.shared.value(for: csv)
            // Apply the new value to the application.
        }
    }
}
// When the owner no longer needs updates:
observation.cancel()
```

`IWRemoteConfigChanges` contiene `previousVersion`, `version`, `updated`, `deleted`, `affectedKeys`, `isEmpty` y `contains(_:)` para enums RawRepresentable con String. Las claves nuevas cuentan como updated. Solo se notifican cambios de valor o eliminación, no cambios de versión sin diferencias. Los nuevos observadores reciben el snapshot actual como cambios desde versión 0 si no está vacío. Un snapshot vacío no emite replay.

### Integración completa en una aplicación SwiftUI

El siguiente ejemplo utiliza una aplicación ficticia, `MyApp`. Separa las claves, la configuración del servicio y la observación de cambios. Todos los ejemplos utilizan APIs públicas del SDK y son compatibles con los mínimos de plataforma del paquete (iOS 15 y macOS 14).

```text
MyApp/
├── MyApp.swift
├── Services/
│   ├── MyAppRemoteConfig.swift
│   └── RemoteConfigManager.swift
└── Views/
    └── ContentView.swift
```

#### 1. MyAppRemoteConfig.swift — Helper de claves y valores

Centraliza los nombres de las claves y sus defaults. Las vistas no necesitan conocer los nombres del backend ni construir `IWRemoteConfigKey` directamente.

```swift
import iWolfAnalyticsKIT

enum MyAppRemoteConfig {

    // MARK: - Keys

    enum Key: String {
        case csvExportEnabled = "CSV_EXPORT_ENABLED"
        case minBuild = "MIN_BUILD"
        case welcomeMessage = "WELCOME_MESSAGE"
    }

    // MARK: - Values

    static var csvExportEnabled: Bool {
        get async {
            await iWolfRemoteConfig.shared.value(
                for: IWRemoteConfigKey(
                    name: Key.csvExportEnabled.rawValue,
                    defaultValue: true
                )
            )
        }
    }

    static var minBuild: Int {
        get async {
            await iWolfRemoteConfig.shared.value(
                for: IWRemoteConfigKey(
                    name: Key.minBuild.rawValue,
                    defaultValue: 1
                )
            )
        }
    }

    static var welcomeMessage: String {
        get async {
            await iWolfRemoteConfig.shared.value(
                for: IWRemoteConfigKey(
                    name: Key.welcomeMessage.rawValue,
                    defaultValue: "Welcome!"
                )
            )
        }
    }
}
```

Uso desde cualquier servicio o controlador asíncrono:

```swift
let enabled = await MyAppRemoteConfig.csvExportEnabled
let minimumBuild = await MyAppRemoteConfig.minBuild
```

#### 2. RemoteConfigManager.swift — Configuración del SDK

```swift
import Foundation
import iWolfAnalyticsKIT

final class RemoteConfigManager {
    func configure() async throws {
        #if DEBUG
        let configuration = IWRemoteConfigConfiguration(
            baseURL: URL(string: "http://localhost:8080")!,
            fetchInterval: 60
        )
        #else
        let configuration = IWRemoteConfigConfiguration()
        #endif

        try await iWolfRemoteConfig.shared.configure(configuration)
    }
}
```

El ejemplo usa el bundle identifier como app key por defecto. Debe existir una aplicación registrada con esa clave en el entorno correspondiente. En un dispositivo físico, localhost apunta al propio dispositivo: utiliza una dirección de desarrollo accesible y configura ATS si procede. En macOS con sandbox habilitado, permite conexiones salientes. Si se desea usar producción en DEBUG, basta con utilizar la configuración por defecto.

#### 3. MyApp.swift — Propietario del observer

`IWRemoteConfigObserver` es un `ObservableObject` del SDK, aislado a `MainActor`. Una única instancia compartida mediante `@StateObject` y `.environmentObject` permite que las vistas reaccionen a los cambios sin crear suscripciones independientes.

```swift
import SwiftUI
import iWolfAnalyticsKIT

@main
@MainActor
struct MyApp: App {
    private let remoteConfigManager = RemoteConfigManager()

    @StateObject private var remoteConfigObserver =
        IWRemoteConfigObserver()

    @State private var isConfigured = false
    @State private var configurationError: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if isConfigured {
                    ContentView()
                } else if let configurationError {
                    Text(configurationError)
                } else {
                    ProgressView()
                }
            }
            .environmentObject(remoteConfigObserver)
            .task {
                guard !isConfigured else { return }

                do {
                    try await remoteConfigManager.configure()
                    remoteConfigObserver.start()
                    isConfigured = true
                } catch {
                    configurationError = "Unable to configure Remote Config."
                }
            }
        }
    }
}
```

Esperar a `configure()` evita leer antes de cargar la caché local, pero no garantiza que haya finalizado el primer fetch de red. `start()` del observer es idempotente. En aplicaciones con varias ventanas, inyecta la misma instancia en cada escena que la necesite y no la detengas al cerrar una sola ventana.

#### 4. ContentView.swift — Reaccionar a cambios de claves

```swift
import SwiftUI
import iWolfAnalyticsKIT

struct ContentView: View {
    @EnvironmentObject private var remoteConfigObserver:
        IWRemoteConfigObserver

    @State private var csvExportEnabled = false

    var body: some View {
        Button("Export CSV") {
            Task {
                guard await MyAppRemoteConfig.csvExportEnabled else {
                    return
                }
                // Export CSV.
            }
        }
        .disabled(!csvExportEnabled)
        .task {
            await refreshExportState()
        }
        .onReceive(remoteConfigObserver.$changes) { changes in
            guard let changes,
                  changes.contains(MyAppRemoteConfig.Key.csvExportEnabled)
            else { return }

            Task {
                await refreshExportState()
            }
        }
    }

    @MainActor
    private func refreshExportState() async {
        csvExportEnabled = await MyAppRemoteConfig.csvExportEnabled
    }
}
```

La lectura inicial carga el valor actual; las notificaciones posteriores solo actualizan la vista cuando cambia o se elimina la clave relevante. Si se elimina, el helper devuelve su default. Se utiliza `onReceive` para mantener compatibilidad con iOS 15; en iOS 17/macOS 14 o posteriores también puede utilizarse `onChange(of:initial:)`:

```swift
.onChange(of: remoteConfigObserver.changes, initial: true) { _, changes in
    guard let changes,
          changes.contains(MyAppRemoteConfig.Key.csvExportEnabled)
    else { return }

    Task {
        await refreshExportState()
    }
}
```

Este modificador sustituye a `onReceive`, no se añade junto a él. Conserva la lectura inicial mediante `.task`.

#### 5. Ciclo de vida del observer

El propietario puede llamar a `remoteConfigObserver.stop()` cuando ya no necesite observar cambios y a `start()` para volver a suscribirse. El adaptador cancela su tarea al destruirse. Detener el observer no detiene el polling del servicio; son ciclos de vida independientes. Las vistas que usan un observer compartido no deben detenerlo individualmente.

El estado inicial deshabilitado evita mostrar una acción habilitada antes de cargar la caché. Si la clave no existe, el ejemplo permite exportar por su default `true`; para restricciones estrictas hay que definir una política de arranque y de funcionamiento offline diferente.

## Fetch y ciclo de vida

```swift
try await iWolfRemoteConfig.shared.fetch()
await iWolfRemoteConfig.shared.stop()
await iWolfRemoteConfig.shared.start()
```

- `fetch()` espera el resultado, comparte una petición en curso y reinicia el scheduler activo al terminar, incluso ante error.
- `stop()` detiene el polling, pero no cancela necesariamente un fetch en curso ni impide uno manual.
- `start()` reanuda el servicio con un fetch inicial si está configurado y detenido.
- `isConfigured` indica configuración local, no éxito de red ni disponibilidad de un snapshot.
- No hay garantía de polling mientras la aplicación esté suspendida o cerrada.

## Contrato HTTP

```http
GET /api/v1/remote-config
Accept: application/json
X-App-Key: <app-key>
X-Installation-UUID: <uuid>
If-None-Match: "<etag>"
```

El último header solo se envía cuando existe ETag. Ejemplo HTTP 200:

```json
{"data":{"version":8,"config":[{"key":"MIN_BUILD","value":4,"type":"integer"}]}}
```

HTTP 200 reemplaza el snapshot completo, incluido el ETag de respuesta. HTTP 304 conserva el snapshot y requiere que se haya enviado un ETag. La versión debe ser no negativa; versión 0 requiere config vacío. Las claves duplicadas y los tipos inválidos rechazan el snapshot completo. El ETag se trata como opaco. No hay delta ni acceso a borradores. El cliente no filtra prefijos internos del backend; no almacenar secretos en Remote Config.

## Caché y errores

La caché persiste en Application Support/<bundle identifier>/RemoteConfig/snapshot_<hash>.json, aislada por URL base y app key. Se carga antes del primer fetch. Si no existe o es ilegible se utilizan defaults. No hay TTL de expiración. Un error de red o snapshot inválido conserva los valores anteriores.

| Error | Comportamiento |
| --- | --- |
| notConfigured / invalidConfiguration | Fetch sin configurar / configuración inválida. |
| invalidAppKey / applicationNotFound / invalidInstallationUUID | Error de identidad; se conserva caché. |
| invalidResponse / invalidSnapshot / duplicateKey | No se acepta la respuesta inválida. |
| rateLimited(retryAfter:) | Bloquea fetches hasta el plazo; acepta segundos o fecha HTTP; fallback al intervalo configurado. |
| serverError(statusCode:) / unexpectedStatusCode | Conserva caché y vuelve a intentar en un ciclo posterior. |
| Error de transporte o disco | Puede propagarse como Error no perteneciente a IWRemoteConfigError. |

El enum también declara `invalidURL`. Los errores automáticos no se propagan a la aplicación. Si falla la escritura de un snapshot válido, se conserva en memoria y se notifica; el fetch manual lanza el error y un 304 posterior reintenta persistirlo. No se vacía la caché por errores de identidad como ocurre con ciertos errores de Analytics.

## Feature flags: recomendaciones de integración

Ejemplos para MyApp: `MIN_BUILD` (Int, 1), `CSV_EXPORT_ENABLED` y `FEATURE_ENABLED` (Bool, true). Son claves de aplicación, no del SDK. Comparar MIN_BUILD con CFBundleVersion y mantener builds crecientes; publicar el mínimo solo cuando la actualización esté disponible. Aplicar las restricciones también en las acciones/controladores, no únicamente en la UI. Decidir explícitamente qué ocurre con sesiones activas y con el arranque offline.

Remote Config no es una frontera de seguridad ni garantiza desactivación inmediata: puede existir caché antigua, falta de red o suspensión. Las restricciones críticas deben imponerse en el servidor cuando corresponda.

## Reliability & Design Guarantees

| Riesgo | Decisión y motivo |
| --- | --- |
| Configuración repetida | Validación de app key y URL; preparación local sin suspensiones antes de publicar configuración. Las siguientes llamadas no sustituyen el entorno. |
| Fetch simultáneo manual/automático | Se reserva fetchTask antes de esperar; todos los consumidores comparten su resultado o error. No se multiplican peticiones por cada vista. |
| Stop durante fetch inicial | lifecycleGeneration se reserva antes de lanzar la tarea inicial; se verifica antes y después del fetch para impedir que un arranque antiguo reactive el polling. |
| Scheduler antiguo finaliza tarde | Generación independiente, cancelación y comprobación de identidad al limpiar tarea. Reset solo si está activo. |
| Picos de instalaciones | Jitter ±5 % por ciclo RELEASE; DEBUG determinista. No se aplica al fetch inicial ni manual. |
| HTTP 429 | Retry-After en segundos o fecha HTTP; fallback al intervalo configurado. Bloqueo también para fetch manual; siguiente polling usa el mayor plazo entre intervalo y espera de servidor. |
| Respuesta inválida | Validar versión, tipos, duplicados y estructura completa antes de sustituir snapshot. Un 304 sin ETag enviado es inválido. |
| Mezcla de versiones | Snapshot público inmutable y claves resueltas en una única llamada al actor; getters centralizados. |
| Notificación obsoleta o salto de versión | resolveUpdate aplica todas las claves si no puede verificar continuidad; evita perder cambios por filtrado prematuro. |
| Clave eliminada | Reemplazo completo, no merge. La lectura vuelve al default, nunca recupera una clave de una versión anterior. |
| Fallo de red o identidad | Mantener última configuración válida; no aplicar stopAndClear de Analytics. |
| Caché corrupta | Continuar sin caché y permitir fetch; defaults hasta disponer de valores. |
| Fallo de persistencia | Mantener snapshot válido en memoria, notificar cambios incluso si falla el guardado y reintentar escritura en un 304 posterior mediante needsPersistence. |
| Entornos mezclados | Archivo de caché identificado por hash de URL base y app key, dentro del bundle. |
| Cambios durante arranque | Registrar AsyncStream antes de resolver snapshot inicial; las notificaciones posteriores quedan disponibles para el consumidor. Replay inicial de valores no vacíos. |
| Observadores abandonados | Continuaciones identificadas por UUID, eliminación al terminar stream y cancelación de tareas por su propietario. |
| Parámetros desconocidos | El SDK no conoce nombres de aplicación; resolveUpdate filtra las claves conocidas del consumidor cuando existe continuidad verificable. Un nuevo nombre con tipo soportado no exige actualizar la app. |

### Patrón centralizado de consumo (Observation)

Alternativa al ejemplo Combine anterior para macOS 14+ e iOS 17+. Es un ejemplo de integración de aplicación, no una nueva clase del SDK. Mantiene una única tarea de observación y una única lectura por actualización; las vistas consumen estado derivado. Para iOS 15–16 conservar el patrón ObservableObject anterior.

```swift
import Foundation
import Observation
import iWolfAnalyticsKIT

@MainActor
@Observable
final class RemoteConfigManager {
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var isConfiguring = false
    @ObservationIgnored private var lastAppliedVersion: Int?
    private var hasLoadedInitialConfig = false
    private(set) var isUpdateRequired = false
    private(set) var csvExportEnabled = false

    var canExportCSV: Bool {
        hasLoadedInitialConfig && !isUpdateRequired && csvExportEnabled
    }

    private var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
            as? String ?? "") ?? 0
    }

    deinit { observationTask?.cancel() }

    func configure() async throws {
        guard !isConfiguring, !hasLoadedInitialConfig else { return }
        isConfiguring = true
        defer { isConfiguring = false }
        try await iWolfRemoteConfig.shared.configure(.init())
        let stream = await iWolfRemoteConfig.shared.observeChanges()
        await refreshConfiguration()
        observationTask = Task { [weak self] in
            for await changes in stream {
                guard !Task.isCancelled else { break }
                await self?.refreshConfiguration(changes: changes)
            }
        }
    }

    private func refreshConfiguration(
        changes: IWRemoteConfigChanges? = nil
    ) async {
        guard let update = await iWolfRemoteConfig.shared.resolveUpdate(
            keys: MyAppKey.allCases,
            changes: changes,
            lastAppliedVersion: lastAppliedVersion
        ) else { return }

        let snapshot = update.snapshot
        for key in update.keys {
            switch key {
            case .minBuild:
                isUpdateRequired = currentBuild < snapshot.value(for: .minBuild)
            case .csvExportEnabled:
                csvExportEnabled = snapshot.value(for: .csvExportEnabled)
            }
        }
        lastAppliedVersion = snapshot.version
        hasLoadedInitialConfig = true
    }
}
```

El ejemplo utiliza MyAppKey y las extensiones del apartado Snapshots. El propietario SwiftUI conserva el manager con `@State`, lo inyecta con `.environment(manager)` y llama configure desde una tarea capturando errores. La vista usa `@Environment(RemoteConfigManager.self) private var remoteConfigManager` y `.disabled(!remoteConfigManager.canExportCSV)`. Validar también en la acción. No hace falta un observer por vista.

Registrar primero el stream evita una ventana sin suscripción; procesar el bucle secuencialmente evita lanzar tareas independientes que apliquen resultados fuera de orden. `resolveUpdate()` omite notificaciones irrelevantes solo cuando existe continuidad verificable; la lectura inicial y los saltos de versión aplican todas las claves. Cada refresh resuelve el snapshot más reciente, no necesariamente la versión histórica indicada por la notificación. La última versión aplicada se guarda después del switch; si la resolución devuelve nil no se modifica. El switch exhaustivo obliga a considerar nuevas claves locales. Las asignaciones no contienen await; no se promete una transacción única de Observation. Una segunda llamada a configure del manager retorna sin esperar la primera.

### Límites y decisiones conscientes

- Readiness local no significa primera respuesta HTTP: sin caché se aplican defaults, incluso si hay una restricción remota todavía no recibida. Para acciones críticas elegir defaults restrictivos o exigir validación de servidor.
- La versión no es una barrera de seguridad ni un mecanismo antirollback; el cliente acepta snapshots válidos sin exigir incremento de versión. Un tipo de servidor desconocido puede invalidar toda la respuesta, a diferencia de un nombre desconocido con tipo soportado.
- No hay TTL, push ni garantía de ejecución durante suspensión. El polling y los cambios de flags no son instantáneos. El stream no tiene límite explícito de buffering; consumidores lentos pueden acumular notificaciones.
- Los errores automáticos se silencian; el fetch manual permite inspeccionarlos. La cancelación de un consumidor no implica cancelar el fetch compartido.
- La integración centralizada anterior es una propuesta basada en el SDK actual; no se ha compilado como aplicación independiente ni completado su validación de UI y sesiones.

## Pruebas

Véase [ARCHITECTURE.md](ARCHITECTURE.md) para la cobertura de Remote Config, concurrencia y limitaciones pendientes.
