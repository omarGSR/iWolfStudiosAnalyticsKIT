# iWolfAnalyticsKIT — Arquitectura

## 1. Alcance y estado

Revisión de referencia del 7 de diciembre de 2026, actualizada el 13 de diciembre para el parche de `resolveUpdate()`. Un único producto y target Swift Package contiene dos servicios independientes: Analytics y Remote Config. Comparten infraestructura de red, identidad y resolución de directorios, pero no configuración, cola ni scheduler.

### Filosofía y modelo de concurrencia

La aplicación es siempre la prioridad. El SDK debe aportar funcionalidades, nunca convertirse en un problema para quien las consume. Se favorecen persistencia local, recuperación controlada, APIs tipadas y separación de responsabilidades sobre dependencias de red en la UI.

Los actores aíslan estado mutable, pero un await permite reentrancia. Por eso se utilizan tareas compartidas, guardas antes de suspender, generaciones de ciclo de vida, reservas de UUID y snapshots inmutables según el servicio. Sendable permite transferir valores entre dominios de aislamiento; no sustituye la validación de invariantes ni demuestra ausencia de carreras lógicas. Los detalles y límites se documentan en las secciones Reliability & Design Guarantees de [ANALYTICS.md](ANALYTICS.md) y [REMOTE_CONFIG.md](REMOTE_CONFIG.md).

| Decisión | Analytics | Remote Config |
| --- | --- | --- |
| Trabajo concurrente | Batches acotados, un ciclo activo | Un fetch compartido |
| Persistencia | Confirmar memoria tras disco | Snapshot válido en memoria incluso si falla disco |
| Recuperación | Backoff global y reintentos individuales | Polling y Retry-After |
| Jitter | No | RELEASE ±5 % |
| Identidad inválida | StopAndClear para dos códigos globales | Conservar caché |
| Coherencia | Mutaciones por UUID y validación de respuesta | Reemplazo completo y snapshot público inmutable |
| Observación | Notificación interna al scheduler | AsyncStream y adaptador Combine opcional |

El Core compartido evita duplicar transporte e identidad sin acoplar los ciclos de vida. La suite personalizada de UserDefaults puede caer en standard si no se resuelve; no garantiza aislamiento estricto entre suites. La cola de Analytics no se separa por entorno, a diferencia de la caché RC.

## 2. Componentes de Analytics

| Componente | Responsabilidad |
| --- | --- |
| `IWAnalyticsClient` | Fachada pública MainActor; entrada síncrona de configuración, tracking y lifecycle; flush asíncrono. |
| `AnalyticsOperationCoordinator` | Encadena operaciones locales en orden de entrada, comparte configuración y captura la barrera de flush sin serializar las peticiones HTTP. |
| `AnalyticsBackgroundFlushCoordinator` | Coordina una tarea de flush en background con generación y lease de ejecución; no cancela escrituras pendientes. |
| `UIKitAnalyticsBackgroundExecution` | Adaptador exclusivo de aplicaciones iOS para solicitar/finalizar el tiempo de ejecución de UIKit. |
| `iWolfAnalyticsKIT` | Actor de entrada pública; configuración, `track`, `sync` y ciclo de vida. |
| `AnalyticsConfiguration` | URL base, app key, tamaño de batch, máximo de reintentos y concurrencia HTTP. |
| `AnalyticsEvent` | Evento con UUID, fecha, nombre, sesión opcional y metadatos. |
| `AnalyticsEventQueue` | Actor que persiste la cola FIFO y los contadores individuales de reintentos. |
| `QueuedAnalyticsEvent` | Evento persistido junto a su información de cola y reintentos. |
| `AnalyticsSyncScheduler` | Decide cuándo evaluar y solicitar la sincronización automática. |
| `AnalyticsSyncPolicy` | Regla de batch completo, intervalo normal y envío forzado. |
| `AnalyticsSyncManager` | Reserva batches, coordina solicitudes concurrentes, procesa resultados y aplica estados de error. |
| `AnalyticsBatchSelector` | Selección de eventos para lotes. |
| `AnalyticsAPIClient` | Serializa el batch y ejecuta `POST /api/v1/events/batch`. |
| `AnalyticsEndpoint` | Centraliza las rutas de API. |
| `AnalyticsBatchResponseProcessor` | Procesa aceptación y rechazo individual de eventos. |
| `AnalyticsGlobalErrorHandler` | Convierte errores de petición/batch en acciones globales. |
| `AnalyticsEventErrorHandler` | Convierte rechazos de un evento en acciones individuales. |
| `AnalyticsSyncState` | Estado de disponibilidad, backoff, detención y tamaño efectivo de batch. |
| `AnalyticsInstallationManager` | Gestiona un UUID persistente por instalación. |
| `AnalyticsDeviceInfo` | Obtiene datos técnicos de la app y dispositivo. |

## 3. Flujo de datos

```text
Aplicación (MyApp / iOS o macOS)
        │
        ├── configure(configuration)
        │       ├── crea dependencias
        │       ├── persiste app_open
        │       └── inicia AnalyticsSyncScheduler
        │
        └── track(eventName, sessionUUID?, metadata?)
                │
                ▼
       AnalyticsEventQueue (JSON persistente)
                │
                └── notificación asíncrona (no espera a HTTP)
                        │
                        ▼
                AnalyticsSyncScheduler
                        │  política + estado del manager
                        ▼
                AnalyticsSyncManager
                        │  reserva lotes sin duplicar eventos en vuelo
                        ▼
                AnalyticsAPIClient
                        │
                        ▼
                POST /api/v1/events/batch
                        │
             ┌──────────┴───────────┐
             ▼                      ▼
       Error global          Respuesta válida
             │               con aceptados/rechazados
             ▼                      │
       GlobalErrorHandler           ▼
                             EventErrorHandler
             └──────────┬───────────┘
                        ▼
               Actualización de cola
                  y estado de sync
```

## 4. API pública y ciclo de vida

`IWAnalyticsClient` es la API ordenada opcional en MainActor. La app registra configuración y operaciones sin crear tareas independientes. Un coordinador interno captura el predecesor y el intento de configuración en cada operación; la persistencia ocurre en la cola existente del actor. El evento se construye en el punto de entrada, conservando su UUID y su fecha aun si la configuración tarda. Un fallo de configuración invalida las operaciones que esperaban ese intento, un fallo de persistencia no bloquea la siguiente operación. La referencia a la última tarea se limpia mediante una generación para evitar que una operación antigua elimine el trabajo más reciente.

El flush toma un snapshot de la tarea de configuración y de la cola de operaciones hasta el momento de la llamada, espera su finalización y llama al flush preexistente. No forma parte de la cadena de escrituras: la latencia HTTP no impide registrar nuevos eventos. Se mantienen los límites/batches/backoff del manager y la semántica best-effort de un flush que puede unirse a una sincronización en curso. La barrera de operaciones no cubre llamadas directas al actor ni implica entrega exactamente una vez o cola vacía.

La capa de lifecycle de iOS usa el mismo coordinador, un snapshot al entrar en background y un adaptador UIKit anotado como no disponible para app extensions. La expiración cancela la tarea de flush y libera el lease; un callback o una finalización antigua no puede cerrar el lease actual. No configura Analytics por un callback de background y no cancela tracking pendiente. macOS continúa sin integración de UIKit.

La API asíncrona original se mantiene:


`iWolfAnalyticsKIT` es un `actor` con singleton `shared` y un inicializador interno para tests. `configure(_:)` se ejecuta una vez por proceso; las llamadas concurrentes esperan la misma tarea de inicialización. Encola un `app_open` antes de arrancar el scheduler.

`track()` construye el evento, lo **persiste** y lanza una tarea para `eventEnqueued()`. La tarea de notificación puede terminar después del retorno de `track()`; la persistencia es la garantía inmediata.

`sync()` solicita al manager sincronizar, sin aplicar los umbrales temporales del scheduler. `applicationDidBecomeActive()` reevalúa la cola si el SDK está configurado. `stopAutomaticSync()` y `startAutomaticSync()` controlan el scheduler, no restablecen automáticamente un manager detenido por error permanente.

El tracker de Engagement es estado interno del actor, configurable mediante `AnalyticsConfiguration.isEngagementTrackingEnabled` (por defecto activo en iOS, forzosamente desactivado en macOS). `applicationDidBecomeActive()` inicia el tramo antes de solicitar la evaluación del scheduler en una tarea separada, sin esperar a la red. `applicationWillResignActive()` consume el tramo una sola vez (antes de cualquier suspensión), descarta duraciones menores de un segundo y utiliza el mismo `track()` persistente con `app_engagement` y `duration_seconds`. No introduce timers ni utiliza el identificador de sesión funcional.

El consumidor debe entregar las transiciones de ciclo de vida de aplicación en orden. Con la API directa del actor debe serializarlas y esperar al tracking de Engagement antes del flush de background; la fachada ordenada centraliza esa coordinación. Los callbacks previos a la configuración se ignoran. Un tramo aún no persistido se pierde ante un cierre inesperado o un error de escritura.

No hay un hook público de cierre obligatorio. El almacenamiento persistente evita que el cierre normal de la aplicación requiera esperar a la red.

## 5. Cola persistente

La cola almacena eventos con sus identificadores y contador de reintentos. La implementación actual utiliza `Application Support/<bundle identifier>/Analytics/events_queue.json` y codificación JSON con fechas ISO 8601.

Operaciones principales:

- `enqueue`: persistir antes de confirmar la inserción.
- `peek`: consultar los eventos FIFO, con exclusión de UUID ya reservados.
- `remove(ids:)`: retirar eventos aceptados o descartados.
- `incrementRetryCount(for:)`: aumentar reintentos **solo** cuando corresponde a un rechazo individual temporal.
- `removeAll()`: persistir la cola vacía y limpiar memoria, disponible en el código actual.

Si una escritura de persistencia falla, la operación no debe tratarse como completada. La cola sobrevive a reinicios de proceso siempre que su archivo permanezca accesible.

## 6. Política de sincronización automática

**Valores por defecto actuales:**

| Condición | Acción |
| --- | --- |
| Cola vacía | No sincronizar. |
| Cola alcanza tamaño efectivo del batch (20 por defecto) | Sincronizar inmediatamente. |
| Hay al menos 3 eventos sin completar batch | Sincronizar tras 300 segundos de antigüedad del evento más antiguo. |
| Hay 1–2 eventos | Forzar evaluación/sincronización a los 20 minutos. |
| Manager en backoff | Esperar hasta `nextRetryAt`. |
| Intento sin progreso de cola | Aplicar cooldown para evitar bucles rápidos. |
| Manager detenido | No programar nuevas solicitudes. |

El scheduler usa `generation` para invalidar evaluaciones antiguas tras stop/restart; `evaluationGeneration` y `needsEvaluation` coordinan evaluaciones sin recursión. Cancela tareas programadas al detenerse y vuelve a evaluar al reiniciarse.

## 7. Concurrencia y selección de batches

`AnalyticsSyncManager` reserva eventos para evitar que dos peticiones HTTP seleccionen los mismos UUID. La configuración limita la cantidad de peticiones simultáneas (2 por defecto en la implementación actual; máximo configurable hasta 4).

La revisión del manager confirmó este comportamiento:

1. Reserva los batches iniciales disponibles.
2. Envía las solicitudes concurrentemente.
3. Procesa cada resultado y libera su reserva.
4. Mientras no se haya observado un error global, puede reservar el siguiente batch.
5. Al observar el **primer error global**, deja de programar nuevos batches, pero espera a que finalicen los que ya estaban en vuelo.
6. Aplica la acción global de mayor prioridad al concluir las solicitudes en curso.

Esto implica que el número de peticiones puede variar según el orden de las respuestas. Los tests `testStopAndClearErrorFirst` y `testStopAndClearSuccessFirst` verifican respectivamente que el error llegue primero y que una respuesta correcta permita programar un batch adicional antes de observar el error.

## 8. Distinción fundamental: error global vs. rechazo individual

**Nunca debe aplicarse una política individual a un error global.**

- **Error global:** falla la petición o el batch completo (respuesta HTTP no satisfactoria, falta de red, etc.). Lo resuelve `AnalyticsGlobalErrorHandler` y lo aplica el manager al estado global.
- **Rechazo individual:** el backend responde correctamente (HTTP 2xx válido) pero marca uno o varios eventos como rechazados. Lo resuelve `AnalyticsEventErrorHandler` y se aplica solo a esos eventos.

### 8.1 Errores globales

| Caso | Acción | Cola | `retryCount` individual |
| --- | --- | --- | --- |
| Sin conexión / fallo de transporte | `retry` | Conservar | No aumenta |
| HTTP 500, 503 y otros 5xx | `retry` | Conservar | No aumenta |
| HTTP 429 | `retry` | Conservar | No aumenta |
| HTTP 413 / batch demasiado grande | `reduceBatchSize` | Conservar y reducir batch | No aumenta |
| `invalid_app_key` global (HTTP 400) | `stopAndClear` | **Vaciar completamente** | No aplica |
| `application_not_found` global (HTTP 404) | `stopAndClear` | **Vaciar completamente** | No aplica |
| HTTP 401 y otros errores globales permanentes | `stop` | Conservar | No aumenta |

Los fallos temporales globales mantienen los eventos para reintentos posteriores con backoff, **sin límite basado en `maxRetries` individual**. No significa reintento continuo sin espera: siempre debe respetarse el estado y el calendario de sincronización.

Los dos errores `stopAndClear` son una **decisión explícita de producto**: el backend ha rechazado la identidad de la aplicación y se descarta la cola existente. El manager detiene la sincronización y persiste el vaciado **después de drenar** los batches ya enviados.

Los demás errores `.stop` preservan los eventos, para que no se pierdan por una detención de configuración o autorización.

### 8.2 Rechazos individuales en respuestas válidas

| Tipo de rechazo | Acción | Efecto |
| --- | --- | --- |
| Temporal conocido (`internal_error`, `service_unavailable`, `rate_limit_exceeded`) | `retry` | Incrementar contador del evento; eliminarlo al superar/agotar la política `maxRetries`. |
| Permanente conocido (UUID, nombre, fecha, campos o metadatos inválidos) | `remove` | Eliminar solo ese evento. |
| Configuración/seguridad individual conocido (`invalid_app_key`, `application_not_found`, `unauthorized`, `forbidden`) | `keep` | Conservar ese evento sin aumentar `retryCount`. |
| Código individual desconocido para esta versión del SDK | `remove` | Eliminar ese evento para evitar colas perpetuas en clientes antiguos. |

`maxRetries` tiene valor por defecto 4 en la configuración de referencia. La lógica de rechazo individual no debe borrar toda la cola salvo que otra política global lo ordene.

**Ejemplo:** una respuesta HTTP 200 con dos eventos aceptados, un rechazo individual `service_unavailable` y un código individual desconocido elimina los aceptados, reintenta el temporal y elimina el desconocido. En cambio, una respuesta HTTP 503 no incrementa los contadores individuales de ninguno de los eventos del batch.

### 8.3 Prioridad de errores concurrentes

Cuando llegan respuestas distintas de batches concurrentes, el manager conserva la acción global de mayor prioridad. En la revisión se estableció que `stopAndClear` tiene prioridad máxima. Los tests existentes también cubren la prioridad de detención frente a reintento y de reducción de batch frente a reintento.

No se debe aplicar una respuesta exitosa tardía para restablecer el estado de error global que ya se ha detectado en el mismo ciclo de sincronización.

## 9. Red y contrato del backend

- Endpoint: `POST /api/v1/events/batch` (construido por `AnalyticsEndpoint`).
- Cuerpo JSON de batch; los eventos incluyen `event_uuid`, `event_name`, `occurred_at`, `session_uuid` opcional y `metadata` opcional.
- La respuesta exitosa permite procesar la lista `data.rejected`.
- Los errores HTTP pueden aportar `error.code`, `error.message` y cabecera `Retry-After`.
- El límite de referencia de batch es 40 eventos, alineado con la constante indicada para el backend.

El contrato definitivo de producción debe validarse con la API desplegada, especialmente límites, errores individuales y compatibilidad de versiones.

## 10. Instalación y datos técnicos

`AnalyticsInstallationManager` mantiene un UUID de instalación en `UserDefaults`, bajo la clave `iWolfAnalytics.installationUUID` en el código actual. `AnalyticsDeviceInfo` recoge versión de app, versión del sistema, identificador técnico del modelo de dispositivo y país cuando están disponibles.

Estos identificadores no deben confundirse con `sessionUUID` (opcional, por evento) ni con `event_uuid` (único por evento). La revisión no constituye una auditoría de privacidad ni verifica la política de conservación del backend.

## 11. Core compartido

| Componente | Responsabilidad |
| --- | --- |
| `HTTPClient` | Transporte URLSession y validación de HTTPURLResponse; permite inyección de sesión. |
| `APIErrorResponse` / `APIErrorDetail` | Decodificación común de error.code y error.message. |
| `InstallationManager` | Actor compartido, UUID persistente y caché en memoria. |
| `StorageDirectory` | Directorios Analytics y RemoteConfig bajo Application Support/bundle identifier. |
| `UserDefaults.resolve` | Suite opcional; usa standard si no puede resolverla. |

El UUID usa la clave histórica `iWolfAnalytics.installationUUID`. Analytics conserva su gestión de versión por separado. El fallback de directorio cuando no existe bundle identifier es `iWolfAnalytics`.

## 12. Remote Config: componentes y flujo

| Componente | Responsabilidad |
| --- | --- |
| `iWolfRemoteConfig` | Actor público, configuración, resolución de actualizaciones, snapshot interno, deduplicación, observadores y ciclo de vida. |
| `IWRemoteConfigConfiguration` / `IWRemoteConfigLimits` | Configuración y límites temporales. |
| `RemoteConfigAPIClient` / `RemoteConfigEndpoint` / `RemoteConfigAPIResponse` | GET condicional, contrato y errores. |
| `RemoteConfigParameter` / `RemoteConfigValue` / `RemoteConfigJSONValue` | Decodificación tipada y JSON anidado. |
| `RemoteConfigSnapshot` / `RemoteConfigStorage` | Snapshot completo y caché atómica por entorno y app key. |
| `RemoteConfigScheduler` | Polling, jitter, reset y cancelación. |
| `IWRemoteConfigKey` / `IWRemoteConfigChanges` | Lectura tipada con default y diferencias entre snapshots. |
| `IWRemoteConfigSnapshot` | Vista pública inmutable y Sendable; versión y lecturas tipadas coherentes, sin detalles de persistencia. |
| `IWRemoteConfigObserver` | Adaptador Combine en MainActor. |

```text
configure → load cache → publish cached changes → initial fetch
                                      ↓
manual fetch / scheduler → shared fetchTask → HTTPClient
                                      ↓
                         200: validate → replace snapshot → persist → notify
                         304: retain snapshot → retry pending persistence
                         error: retain snapshot → retry on later cycle
```

La configuración reserva una generación antes de lanzar el fetch inicial. `stop()` invalida la generación y cancela el scheduler, no la petición compartida en curso. `start()` hace un fetch inicial y solo arranca el scheduler si la generación sigue vigente. Las llamadas concurrentes esperan `fetchTask.value`; el contador interno `joinedFetchCount` mide las llamadas que se unen. Un fetch manual resetea el scheduler activo incluso si falla. El scheduler usa su propia generación para impedir que una tarea antigua limpie una nueva.

El snapshot se reemplaza íntegramente, no se fusiona. La comparación usa valores tipados, no la versión ni la fecha. Las nuevas claves forman parte de `updated`; las eliminadas de `deleted`. El JSON se normaliza con sortedKeys. Los observadores reciben cambios no vacíos y replay inicial si existen valores. La terminación del stream elimina la continuación mediante una tarea del actor.

El almacenamiento usa `snapshot_<SHA256>.json`, con hash de URL base sin barras exteriores, salto de línea y app key. Guarda versión, ETag, valores y fetchedAt. Un fallo de escritura mantiene el nuevo snapshot en memoria, notifica cambios y propaga el error al fetch manual; `needsPersistence` permite reintentar en un 304 posterior. Un fallo de lectura se trata como ausencia de caché.

El scheduler aplica ±5 % en RELEASE, no en DEBUG. El intervalo periódico se limita al rango de configuración; Retry-After puede extenderlo. El actor bloquea también los fetches manuales durante el plazo de rate limit. Los errores automáticos se silencian y se vuelve a intentar en el ciclo siguiente; no se aplica la política stopAndClear de Analytics. Véase [REMOTE_CONFIG.md](REMOTE_CONFIG.md) para contrato y uso.

`currentSnapshot()` es interno y captura versión y valores en una sola operación aislada; los getters del actor delegan en ese modelo. La API pública `resolveUpdate(keys:changes:lastAppliedVersion:)` devuelve opcionalmente una tupla `(snapshot: IWRemoteConfigSnapshot, keys: [Key])`, con claves RawRepresentable & Sendable cuyo RawValue es String.

La resolución compara la versión actual con la última aplicada por el consumidor. Si coinciden, devuelve nil. Solo filtra claves afectadas cuando `changes.previousVersion` coincide con la última versión aplicada y `changes.version` coincide con el snapshot actual; si no hay claves relevantes devuelve nil. Sin cambios disponibles o sin continuidad verificable devuelve todas las claves solicitadas. La selección y captura se realizan sin suspensiones dentro del actor. El consumidor conserva su última versión aplicada y la actualiza después de aplicar el resultado; si recibe nil no avanza esa versión. Una notificación irrelevante puede provocar una resolución completa posterior, de forma conservadora.

La suscripción previa a la lectura inicial resuelve la ventana de arranque del consumidor; el snapshot evita mezclar versiones y la resolución evita aplicar selectivamente cambios que ya no corresponden al estado actual. No garantiza frescura ni entrega de todas las versiones históricas.

## 13. Pruebas y límites

Última ejecución comunicada por el desarrollador: **147 tests correctos**, antes del parche de `resolveUpdate()`. Se han añadido 11 tests (objetivo: 158); no se ha confirmado su ejecución para esta revisión documental. El paquete utiliza Swift Testing y mocks URLProtocol, directorios temporales e inyección interna de dependencias.

- Analytics: configuración concurrente, cola, serialización, errores, selección y envío concurrente, scheduler, instalación y ciclo de vida.
- `RemoteConfigTests`: jitter parametrizado, límites, Retry-After, cambios, almacenamiento, scheduler, defaults y enteros inválidos.
- `RemoteConfigAdvancedTests`: HTTP 200/304/429/500, snapshot inválido, caché ante fallo, replay/eliminación y reintento de persistencia.
- `IWRemoteConfigSnapshotTests`: snapshot vacío, tipos, defaults, JSON y claves RawRepresentable. Los tests avanzados incluyen caché, inmutabilidad entre versiones y equivalencia con getters del actor.
- `RemoteConfigConcurrencyTests`: fetch compartido parametrizado por status, stop durante fetch inicial y restart, múltiples observadores y cancelación.

- `RemoteConfigResolveUpdateTests`: 11 casos añadidos para resolución inicial, misma versión, ausencia de cambios, continuidad, claves desconocidas, saltos de versión, cambios obsoletos, eliminación, coherencia, inmutabilidad y defaults antes de configurar. Pendientes de validación.

La refactorización de diciembre añade `AnalyticsOperationCoordinatorTests` (8 casos) y `AnalyticsBackgroundFlushCoordinatorTests` (4 casos): orden de entradas durante configuración, reintento tras fallo, continuación tras fallo de disco, barrera de flush, tracking durante HTTP, cancelación, integración offline con la cola real y API anterior, denegación/expiración/liberación del tiempo de background y generaciones. Se alinean además los tests de Engagement con la política preexistente por plataforma. Pendientes de ejecución en Xcode (macOS e iOS); no se ha verificado una nueva cifra de tests en verde.

La suite verde no constituye una auditoría de carreras. Queda por verificar específicamente el reset temporal tras fetch manual y la seguridad de los mocks bajo cancelación. No hay un test específico de activación del jitter por configuración de build. La integración local de Remote Config con una aplicación consumidora se ha probado durante el desarrollo; faltan validaciones de publicación, sandbox, suspensión/reanudación y entorno real de producción. No se ha auditado privacidad ni retención del backend.
