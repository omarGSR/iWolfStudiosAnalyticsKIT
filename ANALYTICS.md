# iWolfAnalyticsKIT — Analytics

SDK de analítica de **iWolf Studios** distribuido como **Swift Package**, diseñado para registrar eventos de aplicaciones iOS y macOS y enviarlos al backend de iWolf Studios Analytics mediante una cola persistente.

Guía de integración de Analytics. Para instalación y requisitos, consulta [README.md](README.md).

## API ordenada recomendada para aplicaciones

`IWAnalyticsClient.shared` es una fachada `@MainActor` del actor existente. Registra las operaciones sin crear un `Task` en la app por cada evento.

```swift
import iWolfAnalyticsKIT

// En el contexto @MainActor de la aplicación:
let analytics = IWAnalyticsClient.shared
analytics.configure(AnalyticsConfiguration())
analytics.sendEvent("settings_opened")
await analytics.flush()
```

- `configure` registra una inicialización sin bloquear al llamante; las llamadas repetidas se agrupan. `await waitForConfiguration()` devuelve si el intento registrado ha terminado correctamente.
- `sendEvent` registra la operación de forma síncrona y crea el evento (UUID, fecha y metadata) en ese momento; la persistencia se ejecuta después en el actor, en orden de entrada. Las llamadas sin configuración iniciada se ignoran. Si la configuración falla, las operaciones asociadas se omiten, como en los managers originales; se puede reintentar mediante una nueva llamada explícita a `configure`.
- `flush()` espera el intento de configuración y las operaciones registradas al comenzar la llamada, después solicita el flush ya existente del actor. No inserta HTTP en la cola de operaciones; nuevos eventos pueden persistirse mientras el flush espera la red. Una operación posterior puede entrar en el mismo envío, pero no es requisito de la barrera. Si la persistencia falla, el evento no se considera guardado; los siguientes eventos pueden continuar.
- El cliente registra errores en DEBUG, no los propaga a los llamantes ni garantiza una cola vacía o la entrega. Para esperar confirmación de persistencia o recibir errores utiliza la API asíncrona original del actor.

La fachada y el actor utilizan **la misma instancia del SDK y la misma cola persistente**. No son dos motores de Analytics. El actor sigue ofreciendo `configure`, `track`, `sync` y `flush` para consumidores asíncronos. Conviene no mezclar llamadas de tracking/lifecycle de ambas APIs si se necesita el orden FIFO de la fachada: las llamadas directas al actor no atraviesan su barrera. Se pueden seguir utilizando controles independientes del actor, como `stopAutomaticSync()`.

### Ciclo de vida con la fachada

iOS: en los callbacks de aplicación (o en una traducción de escenas a un estado activo global):

```swift
// applicationDidBecomeActive:
analytics.applicationDidBecomeActive(AnalyticsConfiguration())

// applicationWillResignActive:
analytics.applicationWillResignActive()

// applicationDidEnterBackground:
analytics.applicationDidEnterBackground()
```

La primera activación registra la configuración; si falló se puede reintentar en la siguiente activación. Los callbacks exclusivos de background no inician configuración. El SDK registra el cierre del intervalo de Engagement (incluido el fallback al entrar en background), solicita tiempo adicional a UIKit y espera la barrera antes del flush. Si UIKit deniega ese tiempo, no se inicia un flush de background; el tracking pendiente no se cancela. Las notificaciones repetidas mientras existe un flush de background no adquieren otra tarea. Una generación protege la liberación de la tarea frente a callbacks tardíos y la expiración cancela únicamente la tarea de flush de background, no el tracking encolado. Un envío ya iniciado puede terminar después del vencimiento. No se garantiza persistencia de operaciones que todavía no llegaron al disco antes de que el sistema suspenda o finalice el proceso.

La API de background específica de UIKit solo está disponible para aplicaciones iOS, no app extensions. En macOS usa `configure`, `sendEvent` y `flush`; no se usa UIKit. Los callbacks de ciclo de vida siguen siendo responsabilidad de la app (no hay registro automático de observers).

## Inicio rápido — API asíncrona original

```swift
import iWolfAnalyticsKIT

let configuration = AnalyticsConfiguration(
    baseURL: URL(string: "https://api.iwolfstudios.io")!,
    appKey: Bundle.main.bundleIdentifier ?? ""
)

try await iWolfAnalyticsKIT.shared.configure(configuration)
```

`configure(_:)`:

1. Prepara la cola persistente, el cliente HTTP, el manager y el scheduler.
2. Guarda **un** evento `app_open` por inicialización correcta del SDK en el proceso.
3. Activa la sincronización automática.
4. Es idempotente: llamadas repetidas o concurrentes no duplican la inicialización.

La URL y la app key anteriores son los valores por defecto. La app key debe corresponder a una aplicación registrada.

### Configuración personalizada

El SDK permite personalizar el tamaño de los lotes, los reintentos, la concurrencia y los intervalos de sincronización automática.

```swift
let configuration = AnalyticsConfiguration(
    baseURL: URL(string: "https://api.iwolfstudios.io")!,
    appKey: Bundle.main.bundleIdentifier ?? "",
    batchSize: 20,
    maxRetries: 4,
    maxSimultaneousRequests: 2,
    syncIntervalScheduler: 5 * 60,
    minEventsToSyncScheduler: 3,
    forcedSyncIntervalScheduler: 20 * 60
)

try await iWolfAnalyticsKIT.shared.configure(configuration)
```

Los intervalos se expresan en segundos. Los parámetros se validan automáticamente para mantenerse dentro de los límites admitidos.

La política automática intenta sincronizar cuando se alcanza el tamaño del batch, cuando hay suficientes eventos pendientes durante la comprobación periódica o cuando se alcanza el intervalo de sincronización forzada.

Una llamada manual a `sync()` no requiere alcanzar el mínimo de eventos, aunque sigue respetando las restricciones del estado de sincronización.

## Registrar eventos

```swift
try await iWolfAnalyticsKIT.shared.track("settings_opened")

try await iWolfAnalyticsKIT.shared.track(
    "session_started",
    sessionUUID: UUID(),
    metadata: [
        "session_mode": "discreet_mode",
        "source": "menu_bar"
    ]
)
```

Parámetros de `track`:

| Parámetro | Tipo | Descripción |
| --- | --- | --- |
| `eventName` | `String` | Nombre del evento. |
| `sessionUUID` | `UUID?` | Identificador opcional de sesión. |
| `metadata` | `[String: String]?` | Metadatos opcionales. |

Cada evento tiene su propio UUID y fecha de creación. `track()` **persiste primero** el evento y después notifica al scheduler mediante una tarea asíncrona: no espera a que termine la petición HTTP. Si el SDK no está configurado, lanza `AnalyticsSDKError.notConfigured`.

Los nombres y metadatos deben ajustarse al contrato de cada aplicación.

## Sincronización

La sincronización automática aplica una política interna y el estado del manager. Valores por defecto del código actual:

| Parámetro | Valor |
| --- | --- |
| Tamaño de batch por defecto | 20 eventos |
| Intervalo normal | 300 segundos (5 minutos) |
| Umbral para intervalo normal | 3 eventos |
| Envío forzado de colas pequeñas | 20 minutos |
| Batch completo | Envío inmediato |
| Máximo de reintentos por rechazo individual temporal | 4, por defecto |

También es posible solicitar una sincronización manual:

```swift
try await iWolfAnalyticsKIT.shared.sync()
```

La sincronización manual no está sujeta a los umbrales de cantidad/tiempo del scheduler, pero **sí** respeta el estado del manager (por ejemplo, backoff o detención por error permanente).

## Ciclo de vida de la aplicación

Cuando la aplicación vuelve a estar activa, se puede solicitar una reevaluación de la cola:

```swift
await iWolfAnalyticsKIT.shared.applicationDidBecomeActive()
```

Este método **no** genera un nuevo `app_open`. Solicita la reevaluación del scheduler sin esperar a HTTP, y comienza un intervalo activo si Engagement está habilitado.

### Engagement (opcional)

Actívalo por aplicación durante la configuración, únicamente cuando el backend admita el evento:

```swift
let configuration = AnalyticsConfiguration(
    isEngagementTrackingEnabled: true
)
try await iWolfAnalyticsKIT.shared.configure(configuration)
```

Por defecto está habilitado en iOS; se puede desactivar explícitamente. En macOS está deshabilitado incluso si se solicita activarlo. Llama a `applicationDidBecomeActive()` tras la primera configuración si la aplicación sigue activa, y en cada activación posterior. Cuando deje de estar activa, llama a:

```swift
try await iWolfAnalyticsKIT.shared.applicationWillResignActive()
```

Se registra un único evento común `app_engagement` con metadata `duration_seconds` (entero positivo en formato String), sin `session_uuid`. Se descartan intervalos inferiores a un segundo. Las activaciones repetidas no reinician el intervalo y las desactivaciones repetidas no lo duplican.

El SDK usa `ContinuousClock` desde iOS 16 y en macOS 14+, con `DispatchTime` como alternativa monotónica en iOS 15. No necesita timers; solo registra la diferencia entre activación y desactivación. No transmite valores absolutos del reloj monotónico.

En la API asíncrona original los callbacks de ciclo de vida deben llegar en orden, serializados por el consumidor; la fachada `IWAnalyticsClient` se encarga de ello. Si la app usa escenas, el consumidor debe traducir las transiciones de escena a un único estado activo de aplicación. Antes de hacer `flush()` al entrar en background, hay que esperar al tracking pendiente y a `applicationWillResignActive()`, que persiste el evento antes de retornar. Si todavía no hay configuración, las notificaciones se ignoran; no se cuenta el tiempo anterior a la primera activación registrada. Un cierre inesperado o un error de escritura pueden perder el tramo en curso. El tiempo activo no garantiza interacción humana real.

El Privacy Manifest declara el motivo 35F9.1 de la categoría System Boot Time para la medición local de intervalos; solo se transmite la duración transcurrida.

Para suspender y reanudar la sincronización automática:

```swift
await iWolfAnalyticsKIT.shared.stopAutomaticSync()
await iWolfAnalyticsKIT.shared.startAutomaticSync()
```

Detener el scheduler no elimina los eventos. Reiniciarlo tampoco elimina un estado permanente de detención del manager. No se debe depender de una petición HTTP síncrona durante el cierre de la app: los eventos pendientes permanecen en almacenamiento local para un arranque posterior, salvo las excepciones de descarte descritas abajo.

## Persistencia y entrega

- Los eventos se guardan localmente antes de enviarse.
- La cola usa un archivo JSON en Application Support, bajo el identificador de bundle de la aplicación, en la carpeta `Analytics/events_queue.json` según la implementación inspeccionada.
- Las peticiones usan `POST /api/v1/events/batch`.
- El envío es por lotes; las respuestas pueden aceptar o rechazar eventos individuales.
- La cola persistente permite recuperar eventos tras interrupciones o cierres de la aplicación.

**La entrega no está garantizada**: hay rechazos permanentes, agotamiento de reintentos individuales y errores globales que, por política, pueden vaciar la cola.

## Política de errores — resumen

| Situación | Comportamiento |
| --- | --- |
| HTTP 5xx o error de red | Conservar eventos y reintentar con backoff; sin incrementar `retryCount` individual. |
| HTTP 429 | Reintento global posterior según el estado de sincronización. |
| HTTP 413 | Reducir tamaño efectivo del batch. |
| Error global `invalid_app_key` o `application_not_found` | Detener sincronización y vaciar la cola persistente. |
| Otros errores globales permanentes (p. ej., HTTP 401) | Detener sincronización conservando eventos. |
| Rechazo individual temporal conocido | Incrementar `retryCount` y reintentar hasta el máximo configurado. |
| Rechazo individual permanente o desconocido | Eliminar el evento rechazado. |
| Rechazo individual de configuración/seguridad clasificado como `keep` | Mantener el evento sin incrementar su contador. |

Los errores **globales** de una respuesta HTTP y los rechazos **individuales** de una respuesta válida son rutas distintas. Consulta [`ARCHITECTURE.md`](ARCHITECTURE.md) para las reglas detalladas y las prioridades entre batches concurrentes.

## Identidad y actualizaciones

`InstallationManager.shared` comparte el UUID persistente con Remote Config. `AnalyticsInstallationManager` conserva además `iWolfAnalytics.appVersion` en UserDefaults. En el primer arranque guarda la versión sin emitir `app_update`; si cambia `CFBundleShortVersionString`, encola `app_update` con `old_version` y `new_version`, y confirma la versión después de persistir el evento. Al configurar también se solicita una evaluación de la cola si contiene al menos dos eventos.

## Límites de configuración

| Parámetro | Rango |
| --- | --- |
| `batchSize` | 1–40 |
| `maxRetries` | 0–4 |
| `maxSimultaneousRequests` | 1–4 (default 2) |
| `forcedSyncIntervalScheduler` | 300–2400 s |
| `syncIntervalScheduler` | 5 s hasta la mitad del intervalo forzado |
| `minEventsToSyncScheduler` | 1 hasta max(batchSize − 1, 1) |

La cola de Analytics no está aislada por URL/app key dentro del mismo bundle. Evita cambiar de entorno con eventos pendientes. No existe una garantía de entrega exactamente una vez ni de ejecución en segundo plano cuando el sistema suspende la app.

## Reliability & Design Guarantees

La aplicación es la prioridad: registrar un evento no debe obligar a esperar una petición de red. El SDK separa la aceptación local, la entrega y la política de recuperación. Las siguientes garantías describen el diseño actual, no una promesa de ausencia de fallos.

| Riesgo | Decisión y motivo |
| --- | --- |
| Dos inicializaciones simultáneas | `configurationTask` comparte la inicialización; evita crear dos colas/schedulers y duplicar `app_open` en una inicialización exitosa. Se limpia al finalizar o fallar. |
| Reentrancia durante un envío | `isSyncing` se establece antes del primer await y se libera con defer. Una segunda llamada a sync retorna sin iniciar otro ciclo; no espera necesariamente al primero. |
| Duplicados dentro del ciclo | `inFlightIDs`, `activeBatchCount`, selección FIFO con exclusión de UUID y `attemptedIDs` evitan reservar de nuevo eventos en vuelo o ya intentados en ese ciclo. |
| Saturación de red | TaskGroup con concurrencia acotada (2 por defecto, máximo 4); se repone capacidad al recibir respuestas, no se lanza toda la cola simultáneamente. |
| Eventos añadidos durante HTTP | La cola es un actor; las mutaciones se aplican por UUID al estado vigente, no reemplazando la cola con una copia tomada antes del envío. |
| Escritura fallida | Se prepara el nuevo estado, se persiste atómicamente y solo entonces se confirma en memoria. Una respuesta aceptada seguida de fallo de disco puede ocasionar reenvío. |
| Respuesta incoherente | Se validan todos los índices y UUID de rechazos y su unicidad antes de modificar la cola. Una respuesta inválida conserva el batch y activa recuperación global. |
| Fallos concurrentes | Se dejan de lanzar batches al observar el primer error global; se drenan los ya enviados y se aplica la mayor prioridad: stopAndClear > stop > reduceBatchSize > retry. Un éxito tardío no borra el error. |
| Reintentos agresivos | Backoff global 30, 60, 120, 240, 480, 900 s (máximo 15 min); cooldown si no disminuye la cola. Un fallo de red no consume reintentos individuales. |
| Batch demasiado grande | Reducir a la mitad el tamaño efectivo, mínimo 1, y esperar 30 s; no descartar eventos solo por HTTP 413. |
| Stop/restart durante await | Generaciones del scheduler y validación tras suspensiones; `needsEvaluation` agrupa solicitudes sin recursión y una evaluación antigua no limpia la nueva. |
| Identidad rechazada | Detener antes de intentar vaciar la cola para invalid_app_key/application_not_found. Si falla el vaciado, conservar los datos restantes y mantener la detención. |

### Límites y decisiones conscientes

- El cliente HTTP captura Retry-After, pero el manager de Analytics no lo aplica: HTTP 429 utiliza el backoff global. No hay jitter en Analytics.
- Detener el scheduler no equivale a cancelar todas las solicitudes en vuelo ni a restablecer un manager detenido. El método interno resume no forma parte de la API pública.
- Una inicialización que falla después de persistir app_open puede dejar ese evento en cola; un nuevo intento puede añadir otro. No se promete una transacción de arranque completa.
- Una cola ilegible puede impedir configurar Analytics; a diferencia de Remote Config no se descarta automáticamente. No hay cuota de disco o política de expiración de cola documentada en el código actual.
- La deduplicación local no garantiza entrega exactamente una vez: un servidor puede aceptar una petición cuya respuesta se pierde. La idempotencia final depende del backend.
- Con la API asíncrona original, capturar los errores de configure/track; la fachada los registra en DEBUG. No usar try! para operaciones de almacenamiento. La persistencia local síncrona dentro del actor tiene coste de I/O y serialización.
- La protección de reservas se basa en el flujo de producción serializado por sync; no se ofrece reserveBatches como API pública concurrente independiente.

## Pruebas

Consulta [ARCHITECTURE.md](ARCHITECTURE.md) para cobertura, contrato HTTP y límites de validación.
