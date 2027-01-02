import UIKit

// MARK: - App Delegate
// Начиная с iOS 27 SDK UIKit требует scene-based life cycle: без UIApplicationSceneManifest
// и SceneDelegate приложение падает при запуске (iOS and iPadOS 27 Release Notes, 141837548:
// "Apps built with the latest SDK must adopt the scene-based life cycle or they fail to launch").
// Окно и иерархия контроллеров создаются в SceneDelegate; здесь остаются жизненный цикл процесса,
// конфигурация сцен, единый JailbreakManager и безопасная очистка ядра.
// Эксплойт при запуске приложения НЕ запускается автоматически — только по кнопке.

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    /// Ссылка на окно активной сцены (заполняется из SceneDelegate; система использует window сцены).
    var window: UIWindow?

    /// Единый экземпляр на всё приложение: общий и для SceneDelegate, и для коллбеков процесса,
    /// чтобы krw_deinit вызывался ровно для той сессии, которую открыл пользователь.
    private(set) var jailbreakManager: JailbreakManager?

    /// Возвращает общий менеджер (создаёт при первом обращении). Вызывать только с главного потока.
    func sharedJailbreakManager() -> JailbreakManager {
        if let existing = jailbreakManager {
            return existing
        }
        let created = JailbreakManager(backend: TerminusBackendImpl())
        jailbreakManager = created
        return created
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        application.isIdleTimerDisabled = true
        let uptime = Int(ProcessInfo.processInfo.systemUptime)
        DiagnosticsManager.shared.log("RecPlay Jailbreak запущен (аптайм устройства \(uptime) с). Ожидание Start (krw_init не вызывался).")
        _ = sharedJailbreakManager()
        return true
    }

    /// Конфигурация сцен при подключении. Имя "Default Configuration" совпадает с записью
    /// UISceneConfigurations -> UIWindowSceneSessionRoleApplication в Info.plist (без storyboard).
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// В scene-based life cycle UIKit не вызывает applicationDidEnterBackground (событие уходит
    /// в SceneDelegate.sceneDidEnterBackground). Оставляем метод как резервный и вызываем ту же очистку.
    func applicationDidEnterBackground(_ application: UIApplication) {
        performBackgroundKernelCleanup()
    }

    func applicationWillTerminate(_ application: UIApplication) {
        performTerminateKernelCleanup()
    }

    /// Как и в upstream Terminus (sceneDidEnterBackground), при сворачивании сцены в фон
    /// выполняем krw_deinit с background task, чтобы iOS не заморозила процесс
    /// с не восстановленной очередью сокета (риск kernel panic).
    func performBackgroundKernelCleanup() {
        guard let manager = jailbreakManager else { return }
        let application = UIApplication.shared

        let lock = NSLock()
        var taskID: UIBackgroundTaskIdentifier = .invalid
        var ended = false

        let endTask: () -> Void = {
            lock.lock()
            if ended {
                lock.unlock()
                return
            }
            ended = true
            let current = taskID
            taskID = .invalid
            lock.unlock()

            if current != .invalid {
                DispatchQueue.main.async {
                    application.endBackgroundTask(current)
                }
            }
        }

        taskID = application.beginBackgroundTask(withName: "TerminusKrwDeinit") {
            DispatchQueue.main.async {
                endTask()
            }
        }

        // Всё в фоне: Terminus держит глобальный мьютекс на всё время операции,
        // и синхронный вызов krw_is_ready() на главном потоке (особенно в фоне,
        // где watchdog короткий) убивал приложение посреди инициализации.
        // krw_deinit вызываем всегда, без проверки isKernelReady: сессия может
        // быть уже не «ready» (ошибка/rollback), но её сокет-носитель ещё
        // удерживает изменённую очередь ядра, и закрытие fd без restore даёт
        // панику sbflush.
        DispatchQueue.global(qos: .userInitiated).async {
            DiagnosticsManager.shared.log("Сцена переходит в фон: запускаю krw_deinit для безопасности ядра.")
            manager.stopKernelAccess { _ in
                endTask()
            }
        }
    }

    /// Очистка ядра при завершении процесса: ожидание с таймаутом 4 с на фоновой очереди.
    func performTerminateKernelCleanup() {
        guard let manager = jailbreakManager else { return }

        // Главный поток ждёт DispatchGroup с таймаутом 4с; коллбек поэтому
        // обязан выполняться на фоновой очереди, иначе будет deadlock до таймаута.
        // Как и в performBackgroundKernelCleanup, не пропускаем очистку по
        // isKernelReady: частично восстановленная сессия тоже требует krw_deinit.
        let group = DispatchGroup()
        group.enter()
        manager.backend.shutdownKernelAccess(
            completionQueue: DispatchQueue.global(qos: .userInitiated)
        ) { _ in
            group.leave()
        }
        _ = group.wait(timeout: .now() + 4.0)
    }
}
