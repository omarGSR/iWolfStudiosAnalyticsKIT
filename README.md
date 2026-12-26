# iWolfAnalyticsKIT

Swift Package de **iWolf Studios** para Analytics y Remote Config en iOS y macOS. Los dos servicios pueden utilizarse de forma independiente y comparten infraestructura e identidad de instalación.

| Servicio | Funcionalidad |
| --- | --- |
| Analytics | Eventos, cola persistente, envío por lotes, reintentos y sincronización automática. |
| Remote Config | Configuración tipada, caché offline, ETag, polling y observación de cambios. |

## Requisitos e instalación

- iOS 15+ / macOS 14+.
- Swift tools 6.4 (según Package.swift), Swift Package Manager y Xcode compatible.
- Un único producto `iWolfAnalyticsKIT`, sin dependencias externas declaradas.
- Concurrencia Swift y ApproachableConcurrency habilitada.

En Xcode: File → Add Package Dependencies…

```text
git@github.com:omarGSR/iWolfStudiosAnalyticsKIT.git
```

Selecciona el producto `iWolfAnalyticsKIT` y una referencia publicada del repositorio. La aplicación debe estar registrada en el backend. La URL por defecto es `https://api.iwolfstudios.io`; la app key por defecto es el bundle identifier.

## Inicio rápido

Para apps con callbacks síncronos en MainActor:

```swift
import iWolfAnalyticsKIT

let analytics = IWAnalyticsClient.shared
analytics.configure(AnalyticsConfiguration())
analytics.sendEvent("settings_opened")
await analytics.flush()
```

El cliente ordena configuración, tracking y lifecycle; el actor existente conserva la persistencia y el envío. El flush espera las operaciones anteriores sin bloquear las posteriores durante HTTP. Consulta [ANALYTICS.md](ANALYTICS.md) para integrar el lifecycle de iOS y macOS y conocer sus límites.

La API asíncrona original sigue disponible:

```swift
import iWolfAnalyticsKIT

try await iWolfAnalyticsKIT.shared.configure(AnalyticsConfiguration())
try await iWolfAnalyticsKIT.shared.track("settings_opened")
```

```swift
import iWolfAnalyticsKIT

try await iWolfRemoteConfig.shared.configure(IWRemoteConfigConfiguration())
let key = IWRemoteConfigKey(name: "CSV_EXPORT_ENABLED", defaultValue: true)
let enabled = await iWolfRemoteConfig.shared.value(for: key)
```

Remote Config carga la caché antes de retornar de configure; el fetch inicial se realiza en una tarea asíncrona. Si necesitas esperar la respuesta del servidor, llama a `try await iWolfRemoteConfig.shared.fetch()` y gestiona el error. Cada servicio conserva su configuración inicial durante el proceso.

## Documentación

- [ANALYTICS.md](ANALYTICS.md): integración, configuración, eventos y sincronización.
- [REMOTE_CONFIG.md](REMOTE_CONFIG.md): valores tipados, feature flags, observación y caché.
- [ARCHITECTURE.md](ARCHITECTURE.md): diseño interno, contratos, concurrencia, errores y pruebas.

## Principios de diseño

La aplicación es siempre la prioridad. Analytics persiste antes de enviar y recupera fallos con políticas diferenciadas; Remote Config conserva la última configuración válida y ofrece snapshots inmutables para lecturas coherentes. Ambos utilizan actores, coordinación explícita del ciclo de vida e infraestructura compartida sin acoplar sus servicios. Véanse las secciones Reliability & Design Guarantees de las guías para decisiones, edge cases y límites conocidos.

```swift
enum MyAppKey: String, CaseIterable, Sendable {
    case featureEnabled = "FEATURE_ENABLED"
}

if let update = await iWolfRemoteConfig.shared.resolveUpdate(
    keys: MyAppKey.allCases,
    changes: nil,
    lastAppliedVersion: nil
) {
    let enabled = update.snapshot.value(for: IWRemoteConfigKey(
        name: MyAppKey.featureEnabled, defaultValue: true
    ))
    // Apply enabled to the application.
}
```

## Estado

Revisión documental: 26 de diciembre de 2026, API ordenada y background flush añadidos (12 tests nuevos pendientes de ejecución). Último resultado comunicado: **147 tests en verde**, antes del parche de `resolveUpdate()`. El parche añade 11 tests; objetivo: 158, pendiente de ejecución confirmada. Para ejecutar la suite, abre el paquete en Xcode y utiliza Product → Test (⌘U), o `swift test` con un toolchain y plataforma compatibles. La documentación no implica una nueva ejecución de pruebas ni certificación de producción.
