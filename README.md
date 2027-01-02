# RecPlay Jailbreak — джейлбрейк для iPhone и iPad на iOS 27 (RecPlayJailbreak 0.2.0)

![Версия](https://img.shields.io/badge/version-0.2.0%20(build%202)-2ea043)
![iOS](https://img.shields.io/badge/iOS-27.0%E2%80%9327.2.1-007AFF)
![Архитектура](https://img.shields.io/badge/arch-arm64e-orange)
![Лицензия](https://img.shields.io/badge/license-GPL--3.0-blue)

**RecPlay Jailbreak** (также **RecPlayJailbreak**, **RecPlay JB**) — джейлбрейк-приложение для iPhone и iPad на **iOS 27.0 – 27.2.1** (архитектура **arm64e**). Даёт ядерное чтение и запись памяти через движок **Terminus** (подсистема Apple Neural Engine), устанавливает **Procursus bootstrap** и **Sileo** в `/var/jb`, регистрирует бинарники в **trust cache**, выполняет респринг и запускает Sileo — всё в одном приложении с нативным интерфейсом Swift/UIKit от **RecPlay Studio**.

> **[⬇️ Скачать RecPlay Jailbreak IPA (v0.2.0-build2)](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/releases/download/v0.2.0-build2/RecPlayJailbreak-unsigned.ipa)** — неподписанный `RecPlayJailbreak-unsigned.ipa`, arm64e, iOS 27.0+
>
> [Страница релиза](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/releases/tag/v0.2.0-build2) · [Исходный код](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA) · [Telegram-канал RecPlay Studio](https://t.me/recplaylive_official)

---

## Содержание

- [Что такое RecPlay Jailbreak](#что-такое-recplay-jailbreak)
- [Скачать RecPlay Jailbreak](#скачать-recplay-jailbreak)
- [Возможности](#возможности)
- [Поддерживаемые iOS и устройства](#поддерживаемые-ios-и-устройства)
- [Установка](#установка)
- [Как пользоваться](#как-пользоваться)
- [Как устроен RecPlay Jailbreak](#как-устроен-recplay-jailbreak)
- [Архитектура приложения RecPlay Studio](#архитектура-приложения-recplay-studio)
- [Ограничения и честные предупреждения](#ограничения-и-честные-предупреждения)
- [Сборка IPA](#сборка-ipa)
- [Подпись и установка на iPhone](#подпись-и-установка-на-iphone)
- [Структура проекта](#структура-проекта)
- [Частые вопросы о RecPlay Jailbreak (FAQ)](#частые-вопросы-о-recplay-jailbreak-faq)
- [Лицензия](#лицензия)
- [Авторы и ссылки](#авторы-и-ссылки)

---

## Что такое RecPlay Jailbreak

**RecPlay Jailbreak** — самостоятельное приложение для iPhone и iPad, разработанное в **RecPlay Studio**, и инфраструктурный комплекс вокруг него: сборка в Xcode 27, CI на GitHub Actions, подпись Apple ID и установка на устройство.

RecPlay Jailbreak работает на **iOS 27.0 – 27.2.1** и использует технику эксплуатации интерфейса **Apple Neural Engine** (открытый движок **Terminus**), встроенную в приложение как единый бинарный модуль:

1. **Kernel R/W.** Чтение и запись памяти ядра (`krw_kreadbuf` / `krw_kwritebuf`), вычисление KASLR slide и базового адреса ядра.
2. **Jailbreak в одно нажатие.** Кнопка **Jailbreak** автоматически выполняет весь цикл: Terminus → Procursus bootstrap → Sileo → trust cache → респринг → запуск Sileo.
3. **Установка Sileo.** Загрузка официального Procursus bootstrap 1900 и официального rootless-пакета Sileo 2.5.1 с проверкой SHA-256, распаковка `ar`/`tar`/`xz`/`zst`/`gz` и установка файлов в `/var/jb`.
4. **Trust cache.** Регистрация cdhash бинарников Sileo и dpkg в trust cache ядра с проверкой результата.
5. **Модуль SPTM.** Извлечение прошивки SPTM из памяти ядра, построение таблиц трансляции и обход read-only защиты страниц (iOS 27, arm64e — iPhone и iPad).

Интерфейс приложения — полностью нативный **Swift + UIKit**, на русском языке, на Liquid Glass, без Storyboard и без SwiftUI.

## Скачать RecPlay Jailbreak

Готовый неподписанный IPA публикуется в GitHub Releases после каждой успешной сборки в CI:

| Файл | Ссылка | Примечание |
| --- | --- | --- |
| **RecPlayJailbreak-unsigned.ipa** | [Скачать IPA](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/releases/download/v0.2.0-build2/RecPlayJailbreak-unsigned.ipa) | Неподписанный, arm64e, iOS 27.0+ |
| Релиз v0.2.0-build2 | [Страница релиза](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/releases/tag/v0.2.0-build2) | Описание, SHA-256 в сводке запуска Actions |
| Сборки CI | [GitHub Actions](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/actions) | Workflow **Build iOS IPA** (Xcode 27.2, arm64e) |

`.ipa` из CI не подписан — перед установкой его необходимо подписать сертификатом разработчика вашего Apple ID: **Signet**, **3uTools**, **AltStore**, **Sideloadly**, **PlumeImpactor** или скриптом `scripts/sign-and-install.sh` (см. раздел [Подпись и установка](#подпись-и-установка-на-iphone)).

## Возможности

- **Kernel R/W через Terminus.** Эксплойт ANE (`PlanarMap`, `0x581`), поиск KASLR slide без зашитой таблицы смещений, сокет-носитель для страниц по 16 КБ, штатная деинициализация `krw_deinit` с восстановлением очереди сокета.
- **Одна кнопка Jailbreak.** Автоматизированная последовательность шагов с честными статусами: Terminus → Procursus bootstrap → Подготовка Sileo → Установка → Trust cache → Респринг → Запуск Sileo.
- **Проверка чтения ядра.** Контрольное чтение заголовка Mach-O ядра (`MH_MAGIC_64`, `cf fa ed fe`, `CPU_TYPE_ARM64`, `KRW SELFTEST PASS`).
- **Повторный запуск из установленного состояния.** Если Sileo уже установлен, приложение проверяет установку, чинит зависимости и доводит процесс до запуска Sileo.
- **Удаление джейлбрейка.** Кнопка удаления убирает Procursus bootstrap и Sileo из `/var/jb`; записи trust cache действуют до перезагрузки.
- **Диагностика.** Экран статуса (Terminus, bootstrap, Sileo, trust cache, SPTM), read-only диагностика сегментов ядра и trust cache, экспорт журнала в `Documents/RecPlayLogs` и меню «Поделиться».
- **Просмотр пакетов Sileo.** Чтение базы dpkg (`/var/jb/Library/dpkg/status`) с поиском и карточкой пакета.
- **Поддержка iPhone и iPad.** 39- и 42-битные указатели ядра, универсальная проверка диапазонов адресов и SPTM-модуль для arm64e устройств обоих семейств.

## Поддерживаемые iOS и устройства

- **Операционная система:** iOS **27.0 – 27.2.1**.
- **Эталонные сборки:** `24A446` (iOS 27.0.1), `24A94425` (iOS 27.1), `24B156` (iOS 27.2.1).
- **Блокируемые системы:** iOS ниже 27.0 (включая iOS 26.x), iOS 27.3.0 и новее, а также любые сборки с префиксом `24C5037` (линейка iOS 27.3 beta — Apple закрыла используемые векторы ANE и LZFSE).
- **Аппаратная платформа:** `arm64e` с поддерживаемым интерфейсом Apple Neural Engine (`AppleH11ANEInterface`, `AppleH16ANEInterface`).

### Подтверждённые пары «устройство + сборка»

Следующие 8 конфигураций проверены на физическом железе и зашиты в `CompatibilityStatus` (`DeviceProfile.swift`):

| Устройство | Идентификатор (`hw.machine`) | Версия iOS | Сборка (`kern.osversion`) |
| --- | --- | --- | --- |
| iPhone 11 | `iPhone12,1` | 27.2.1 | `24B156` |
| iPhone 11 Pro | `iPhone12,3` | 27.2.1 | `24B156` |
| iPhone 11 Pro Max | `iPhone12,5` | 27.2.1 | `24B156` |
| iPhone SE (2-е поколение) | `iPhone12,8` | 27.0.1 | `24A446` |
| iPhone SE (2-е поколение) | `iPhone12,8` | 27.2.1 | `24B156` |
| iPhone 18 Pro | `iPhone19,2` | 27.0.1 | `24A446` |
| Модель `iPhone19,4` | `iPhone19,4` | 27.1 | `24A94425` |
| iPad mini (A17 Pro, Wi-Fi) | `iPad16,1` | 27.2.1 | `24B156` |

**Другие устройства в диапазоне iOS 27.0 – 27.2.1.** Для остальных моделей и сборок внутри допустимого диапазона `CompatibilityStatus` возвращает `requiresVerification` («проверка на устройстве»): движок вычисляет раскладку структур напрямую из `kernelcache` устройства, а не берёт адреса из жёсткой таблицы, и при любом несовпадении срабатывает политика fail-closed до изменения памяти ядра.

В комплект `.app` входят 12 проверенных HWX-шаблонов ANE (`resources/*.hwx`) и 8 исследовательских JSON-профилей устройств (`Terminus-Source/Terminus-main/device_profiles/`).

## Установка

1. **Скачайте** `RecPlayJailbreak-unsigned.ipa` со [страницы релиза](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/releases/tag/v0.2.0-build2).
2. **Подпишите** его своим Apple ID через Signet, 3uTools, AltStore, Sideloadly или PlumeImpactor (UDID устройства должен быть в профиле подписи).
3. **Установите** подписанный IPA на iPhone или iPad.
4. **Доверьте разработчику:** «Настройки» → «Основные» → «VPN и управление устройством» → выберите ваш Apple ID → «Доверять». При необходимости включите режим разработчика.

Особенности бесплатного Apple ID: сертификат действует 7 дней, одновременно можно держать до 3 приложений, после переустановки данные внутри приложения не сохраняются.

## Как пользоваться

1. **Подключитесь к Wi-Fi.** На первом холодном запуске Terminus получает точный `kernelcache` под модель и сборку устройства — это может занять от десятков секунд до 4–5 минут.
2. **Нажмите «Jailbreak».** Приложение последовательно выполнит шаги и покажет статус каждого: Terminus, Procursus bootstrap, Подготовка Sileo, Установка, Trust cache, Респринг, Запуск Sileo.
3. **Дождитесь респринга.** После установки SpringBoard перезапустится, и Sileo появится на домашнем экране.
4. **Не закрывайте приложение во время работы с ядром.** Перед выходом всегда нажимайте штатную остановку и дождитесь завершения `krw_deinit` — иначе закрытие сокета-носителя может привести к панике ядра. При уходе в фон очистка запускается автоматически (`SceneDelegate`).
5. **Удаление джейлбрейка** — отдельной кнопкой на главном экране; удаляются Procursus bootstrap и Sileo, записи trust cache сбрасываются перезагрузкой.

## Как устроен RecPlay Jailbreak

### 1. Terminus: доступ к ядру через Apple Neural Engine

1. **Вектор `PlanarMap` (`0x581`).** Уязвимость драйвера ANE позволяет работать с плоскостями памяти вне штатного диапазона 0–3. Цепочка шаблонов (`zero`, `write_max`, `read_h12`, `write_exact6`) превращает выход за границы в примитив чтения и записи.
2. **Поиск KASLR slide.** Анализируется усечённый поток декомпрессии LZFSE (`bvxn`) ядерного кеша и проводится статистическое голосование по адресам возврата — `kaslr_slide` вычисляется без зашитой таблицы смещений, а раскладка структур выводится из реального `kernelcache` устройства.
3. **Сокет-носитель.** Поверх примитива работает канал обмена страницами по 16 КБ через `recv(..., MSG_PEEK)` и `send` с контролем состояния через `host_statistics64`. При штатной деинициализации очередь сокета восстанавливается (6 изменённых слов `mbuf`).

### 2. Модуль SPTM (`SPTMBypass`)

На iOS 27 (arm64e — iPhone и iPad) памятью ядра управляет монитор **SPTM** (Secure Page Table Monitor). Модуль `SPTMBypass` в `Backend/SystemManager/SystemManager.swift`:

- по символу ядра `sptm_args` находит отладочный заголовок SPTM/TXM и живой адрес образа SPTM;
- читает Mach-O SPTM целиком и сохраняет его в `Documents/RecPlayLogs/sptm.runtime.release`;
- находит символы `ptov_table`, `kernel_pmap`, `cpu_ttep`, `gPhysBase`, `gVirtBase`, `gPhysSize`, строит таблицы трансляции 16 КБ страниц (4 уровня) и проверяет права (AP) записей;
- умеет точечно снимать read-only защиту страницы на время записи (`writeReadOnlyPage`), возвращая запись таблицы на место.

Модуль работает **только на чтение** и вызывается по явному запросу (например, `SPTMBypass.extractRuntimeFirmware()`): извлекает прошивку SPTM, считает таблицы страниц — без изменения памяти ядра. При старте ядра автоматически не запускается, чтобы не удлинять инициализацию Terminus.

### 3. Защита от паник ядра

- **Проверка диапазонов указателей.** `isKernelPointer` / `decodeSMRPointer` (Swift и `krw_bridge.m`) проверяют 39-битный (`0xffffffdc00000000 – 0xfffffffbffffffff`) и 42-битный (`0xfffffe0000000000 – 0xfffffecfffffffff`) диапазоны ядра; малые числа не декодируются как компактные SMR-указатели — это исключает чтение по адресу `0xffffffc000000018` и панику `copy_validate_kernel_addr` в `copyio.c`.
- **Защита read-only сегментов.** Перед записью проверяется, не лежит ли адрес в read-only сегменте образа ядра или в RO-зоне zone map (`GZAlloc`).
- **Без записи в `proc_ro`.** Прямая подмена `ucred` (`p_ucred` в RO-зоне) отключена (`isUcredSubstitutionEnabled = false`): установка идёт через sandbox-путь `RPKBeginRootFileWrite`, поэтому паника `Zone: cred, Submap: RO` на iOS 27 не возникает.
- **Только ручной старт.** При открытии приложения эксплойт не запускается — интерфейс лишь считывает пассивный флаг готовности `krw_is_ready()` под `NSRecursiveLock`.
- **Контролируемое завершение.** `applicationWillTerminate` выполняет очистку на фоновой очереди с таймаутом 4 секунды; `SceneDelegate.sceneDidEnterBackground` — с `beginBackgroundTask`.

### 4. Установщик Sileo и trust cache

- Скачивает официальный Procursus bootstrap 1900 (`bootstrap-iphoneos-arm64.tar.zst`, 20 772 810 байт) с `apt.procurs.us` и сверяет SHA-256 архива.
- Скачивает официальный rootless-пакет Sileo 2.5.1 (`org.coolstar.sileo`, `iphoneos-arm64`) с GitHub Releases и сверяет SHA-256 всего `.deb`.
- Разбирает `ar` и `control.tar` (`Package`, `Architecture`, версия), распаковывает `data.tar.xz` (LZMA2/xz), `data.tar.zst` (zstd, включая прямые веса Хаффмана), `data.tar.gz` и несжатый `data.tar`.
- Извлекает tar (файлы, каталоги, симлинки, жёсткие ссылки, GNU longname, PAX-пути) с нормализацией rootless-путей `./var/jb/...` относительно `/var/jb`.
- Записывает файлы в `/var/jb` из sandbox через kernel R/W (sandbox-escape и правка APFS fsnode), а если каталог всё равно недоступен — в резервный `Documents/jbroot` (виден в Files).
- Регистрирует `Sileo.app` в LaunchServices (аналог uicache), добавляет cdhash Sileo и dpkg в trust cache (`KernelTrustCache`) и отправляет респринг SpringBoard через `SBSRelaunchAction` / `FBSSystemService` (приватные фреймворки загружаются динамически через `dlopen`).

## Архитектура приложения RecPlay Studio

Приложение написано на **Swift + UIKit** с низкоуровневым мостом на **Objective-C / C** (`gnu17`, ARC). Интерфейс строится программно, без Storyboard и без SwiftUI. В проекте 14 собственных модулей Swift, каждый из которых отвечает за отдельную подсистему.

### 1. Нативный клиентский слой и жизненный цикл сцен

- `Application/AppDelegate.swift` — конфигурация `UISceneSession` (`configurationForConnecting`), единый экземпляр оркестратора `sharedJailbreakManager()` и очистка ядра при завершении процесса.
- `Application/SceneDelegate.swift` — главное окно через `UIWindow(windowScene:)` и перехват ухода в фон (`sceneDidEnterBackground`): в среде сцен iOS 27 системный коллбэк `applicationDidEnterBackground` не вызывается.
- `Info.plist` — полноценный `UIApplicationSceneManifest` с классом `$(PRODUCT_MODULE_NAME).SceneDelegate` и `UILaunchScreen`.

### 2. Оркестрация сессии (`JailbreakManager`)

- Флаг занятости `isBusy` сериализует операции и исключает одновременный запуск двух инициализаций движка.
- Выполнение разделено между главной очередью интерфейса и выделенной очередью работы с ядром.
- Команда остановки и восстановления ядра не блокируется флагом `isBusy` — пользователь всегда может прервать сессию штатно.
- При частичной ошибке инициализации состояние ядра приводится в исходное автоматически.

### 3. Мост между Swift и движком (`krw_bridge`)

- `krw_bridge.h` / `krw_bridge.m` — собственный Objective-C слой интеграции RecPlay Studio, подключённый через `Bridging-Header.h`.
- Экспортируемые функции `RPJKrw*` (инициализация, деинициализация, готовность, чтение/запись ядра, база и KASLR slide, последняя ошибка, контрольный Mach-O тест, код статуса) и `RPJSystemInfoValue` (`sysctlbyname`: `hw.machine`, `kern.osversion`).
- Логи движка передаются в Swift в реальном времени через callback — журнал сразу отображается на экране приложения.

### 4. Интеграция и сборка низкоуровневого движка

- Движок расположен в `Terminus-Source/Terminus-main/` и включён в цель приложения напрямую, без внешних бинарных зависимостей.
- 17 исходных файлов ядра техники (модули `krw`, `kaslr`, `transport`, `target`, `libgrabkernel2`, `partial`, `hwx_layout`, `kernel_layout`, `appledb`, `utils`) компилируются вместе с кодом приложения.
- Точечные флаги компиляции (`-DKRW_SETUP_ONLY=1`, ARC, `gnu17`), системные библиотеки `libcompression` и `libz`.
- Целевая архитектура строго `arm64e` (`ARCHS[sdk=iphoneos*] = arm64e`), минимальная цель развёртывания — iOS 27.0 (`IPHONEOS_DEPLOYMENT_TARGET = 27.0`).
- В `RecPlayJailbreak.entitlements` запрашивается только `get-task-allow` — корректная отладочная подпись профилем разработчика, совместимая с бесплатным Personal Team.

### 5. Тестирование (`XCTest`)

Доступ к ядру спрятан за протоколом `KernelBridge`: в приложении работает реализация поверх моста `RPJ*`, а в тестах — независимая `MockKernelBridge`. `Tests/UnitTests/JailbreakTests.swift` содержит **21 сценарий XCTest**:

- матрица допустимых версий iOS и номеров сборок, блокировка `24C5037*` и систем ниже 27.0;
- переходы состояний Start/Stop, защита от повторного входа, обработка ошибок;
- установщик Sileo: разбор `ar` и `tar`, SHA-256 и `control.tar`, распаковка `xz`/`zstd` (прямые веса Хаффмана), реальный официальный `.deb`, резервная установка в контейнер;
- Procursus bootstrap и классификация read-only сегментов ядра (SPTM).

### 6. Подсистемы

- `Backend/SystemManager/SystemManager.swift` — системная информация, `KernelPrivilegeEscalation`, `KernelTrustCache` (read-only защита и trust cache), `SPTMBypass` (SPTM);
- `Backend/TerminusBackend/TerminusBackend.swift` — протокол `KernelBridge`, `LiveKernelBridge`, `MockKernelBridge`;
- `Bootstrap/BootstrapManager/BootstrapManager.swift` — проверка `/var/jb`, Procursus bootstrap 1900, установщик Sileo 2.5.1;
- `Compatibility/DeviceProfiles/DeviceProfile.swift` — проверка версий и сборок iOS, 8 подтверждённых пар, fail-closed;
- `Security/TrustManager/TrustManager.swift`, `Packages/PackageManager/PackageModel.swift`, `Tweaks/InjectionFramework/Tweak.swift` — модели доверия, пакетов и твиков;
- `Application/Diagnostics/Diagnostics.swift` — потокобезопасный журнал и экспорт логов.

## Ограничения и честные предупреждения

- **Диапазон iOS:** только 27.0 – 27.2.1 (не `24C5037*`). На iOS 26.x и 27.3+ эксплойт неприменим.
- **Нестабильность на непроверенных конфигурациях:** для моделей вне списка подтверждённых пар статус — `requiresVerification`; риск паники ядра выше.
- **Не закрывайте приложение во время сессии ядра** и всегда выполняйте штатную остановку `krw_deinit` перед выходом.
- **Изменения памяти ядра не персистентны:** перезагрузка возвращает штатное состояние ядра; записи trust cache действуют до перезагрузки.
- **Требуется сеть** при первом запуске (kernelcache Terminus) и при установке Sileo (Procursus bootstrap и `.deb`).
- **Бесплатный Apple ID:** подпись живёт 7 дней, затем требуется переподпись.
- **Откат iOS** с 27.3+ на 27.0 – 27.2.1 после закрытия подписи Apple невозможен.
- **Sileo:** установщик раскладывает Procursus bootstrap и Sileo и регистрирует trust cache; сторонние твики (ElleKit) и менеджер твиков в эту версию не входят. Кнопки моделей твиков — прикладная часть интерфейса и не имитируют инъекцию.

## Сборка IPA

### Вариант 1. GitHub Actions (без своего Mac)

Workflow **Build iOS IPA** (`.github/workflows/build-ipa.yml`) уже в репозитории:

1. Откройте вкладку **Actions** → workflow **Build iOS IPA** → **Run workflow** (`runner_label`: `xcode-27`, при необходимости включите `run_tests`).
2. По завершении скачайте артефакт `RecPlayJailbreak-unsigned` или `.ipa` из GitHub Release.

CI прогоняет `python3 scripts/verify_project.py` (статическая верификация проекта, тысячи проверок), аудит движка (`clang -Wall -Wextra -Werror`), собирает Release IPA под `arm64e` в Xcode 27.2 и публикует его в Release `v0.2.0-build2` (SHA-256 печатается в сводке запуска), затем при включённом `run_tests` прогоняет XCTest на iOS Simulator. Изменения только в `README.md` и `docs/**` сборку не запускают (`paths-ignore`).

### Вариант 2. Сборка на своём Mac с Xcode 27

```bash
python3 scripts/verify_project.py
./scripts/build-ios.sh
```

Или одной командой с автоустановкой на подключённый iPhone:

```bash
bash scripts/build-on-mac.sh --mode install -y
```

`scripts/build-on-mac.sh` поддерживает `--mode install|signed|unsigned`, находит Team ID в Keychain и устройство через `xcrun xctrace`, пишет логи в `build/logs/`. Подробности — в `BUILD_ON_MAC.md`.

### Автоматическая сборка с любого ПК (включая Linux)

```bash
export GITHUB_TOKEN="ваш_токен_github"
python3 scripts/push_and_build_ipa.py \
  --zip RecPlayJailbreak-source.zip \
  --repo <логин>/<репозиторий> \
  --runner-label xcode-27 \
  --output RecPlayJailbreak-unsigned.ipa \
  --yes
```

## Подпись и установка на iPhone

### Подпись с Linux через `sign-and-install.sh`

Требования: Linux на `x86_64`, iPhone по USB, `plumesign` и `ideviceinstaller`, библиотеки libimobiledevice.

```bash
plumesign account login -u "ваш_apple_id@example.com"
./scripts/sign-and-install.sh \
  --input RecPlayJailbreak-unsigned.ipa \
  --udid ВАШ_UDID_УСТРОЙСТВА
```

Полезные параметры: `--no-install` — только подписать и проверить; `-o /путь/signed.ipa` — сохранить в указанный файл; без `--udid` скрипт запросит выбор устройства.

### Графические инструменты

- **Signet** — подпись IPA под Apple ID;
- **3uTools** — раздел подписи IPA с Apple ID;
- **AltStore** / **Sideloadly** — установка с переподписью;
- **PlumeImpactor** — GUI-версия `plumesign`.

Не публикуйте подписанный персональный IPA с вашим `embedded.mobileprovision`: в нём Apple ID, Team ID и список UDID. Для публичного скачивания предназначен unsigned IPA.

## Структура проекта

```text
RecPlayJailbreak/
├── Application/                         # Swift/UI слой RecPlay Studio
│   ├── AppDelegate.swift                # UIApplicationDelegate, конфигурация сцен, безопасный shutdown
│   ├── SceneDelegate.swift              # UIWindow(windowScene:), авто-очистка ядра в sceneDidEnterBackground
│   ├── Controllers/
│   │   ├── MainController.swift         # Главный экран, установщик Sileo, статус, read-only диагностика, пакеты Sileo
│   │   └── JailbreakManager.swift       # Оркестратор сессии, состояние isBusy, очереди и координация
│   ├── Diagnostics/Diagnostics.swift    # DiagnosticsManager: журнал событий и экспорт логов
│   └── UI/                              # Карточка устройства и индикаторы стадий
├── Backend/
│   ├── TerminusBackend/TerminusBackend.swift   # Протокол KernelBridge, LiveKernelBridge, MockKernelBridge
│   └── SystemManager/SystemManager.swift       # Privilege/TrustCache/SPTMBypass и системные сведения
├── Compatibility/DeviceProfiles/DeviceProfile.swift  # 8 подтверждённых пар, fail-closed
├── Bootstrap/BootstrapManager/BootstrapManager.swift # /var/jb, Procursus bootstrap, установщик Sileo
├── Packages/PackageManager/PackageModel.swift        # Модели пакетов
├── Security/TrustManager/TrustManager.swift          # Контур доверия
├── Tweaks/InjectionFramework/Tweak.swift             # Модели твиков
├── krw_bridge.h / krw_bridge.m           # Мост Swift <-> Objective-C/C (RPJ*), коллбек логов
├── Bridging-Header.h                     # Объявления моста для Swift
├── Info.plist                            # UIApplicationSceneManifest, UILaunchScreen
├── RecPlayJailbreak.entitlements         # Только get-task-allow
├── Assets.xcassets/                      # Иконка приложения
├── RecPlayJailbreak.xcodeproj/           # Проект Xcode и схема RecPlayJailbreak
├── Tests/UnitTests/JailbreakTests.swift  # 21 сценарий XCTest на MockKernelBridge
├── Terminus-Source/Terminus-main/        # Движок Terminus (17 исходников, 12 HWX, 8 JSON-профилей, GPL-3.0)
├── .github/workflows/build-ipa.yml       # CI: Xcode 27.2, arm64e, публикация IPA в Releases
└── scripts/                              # generate_xcodeproj.py, verify_project.py, build-ios.sh,
                                          # push_and_build_ipa.py, fetch-ci-ipa.sh, sign-and-install.sh
```

При изменении состава исходных файлов проект пересобирается генератором и проверяется верификатором:

```bash
python3 scripts/generate_xcodeproj.py
python3 scripts/verify_project.py
```

## Частые вопросы о RecPlay Jailbreak (FAQ)

**Что такое RecPlay Jailbreak?**
RecPlay Jailbreak — джейлбрейк-приложение для iPhone и iPad на iOS 27.0 – 27.2.1 (arm64e) от RecPlay Studio. Оно получает ядерное чтение и запись памяти через движок Terminus (Apple Neural Engine), устанавливает Procursus bootstrap и Sileo, регистрирует trust cache и запускает Sileo.

**На каких iPhone и iPad работает RecPlay Jailbreak?**
На arm64e устройствах с iOS 27.0 – 27.2.1 (сборки не из линейки `24C5037*`). Восемь конфигураций подтверждены на физическом железе (см. таблицу выше); для остальных моделей в диапазоне статус — «проверка на устройстве».

**Как скачать RecPlay Jailbreak?**
Неподписанный IPA лежит в GitHub Releases: [RecPlayJailbreak-unsigned.ipa](https://github.com/mrkgava-sudo/RecPlayJailbreak-IPA/releases/download/v0.2.0-build2/RecPlayJailbreak-unsigned.ipa). Подпишите его своим Apple ID (Signet, 3uTools, AltStore, Sideloadly) и установите.

**Почему IPA не подписан?**
Подписанный персональный IPA содержал бы Apple ID, Team ID и UDID. Неподписанный файл безопасно публиковать: каждый подписывает его своим Apple ID.

**Нужен ли Mac?**
Нет. Готовый IPA собирается в GitHub Actions на macOS-раннере (`xcode-27`). Mac с Xcode 27 нужен только для локальной сборки или подписи.

**Работает ли RecPlay Jailbreak на iOS 26 или 27.3?**
Нет: на iOS 26.x и 27.3+ (включая `24C5037*`) эксплойт ANE/LZFSE неприменим — приложение покажет статус `unsupported`.

**Можно ли перезагружать устройство?**
Да — изменения в памяти ядра не персистентны, перезагрузка возвращает штатное состояние. Перед выходом из приложения обязательно нажимайте штатную остановку (`krw_deinit`).

**Где обсуждают RecPlay Jailbreak?**
Telegram-канал RecPlay Studio: [@recplaylive_official](https://t.me/recplaylive_official), контакт: [@recplay_official](https://t.me/recplay_official).

## Лицензия

Проект распространяется под лицензией **GNU General Public License v3.0**. Полный текст и сопутствующие условия — в файле `Terminus-Source/Terminus-main/LICENSE.txt`.

Низкоуровневая техника эксплуатации ANE и сопутствующие библиотеки интегрированы из открытого проекта Terminus (`Terminus-Source/`). Все исходные уведомления об авторстве и copyright-заголовки в файлах движка сохранены в неизменном виде.

## Авторы и ссылки

- **RecPlay Studio (Pavel Hursky)** — главный разработчик
- **RustA12+** — создатель Terminus
- **Signet** — компилятор джейлбрейка
- **@nentroe** — компилятор: https://t.me/nentroe
- **@chapez** — разработчик: https://t.me/chapez
- Telegram-канал: https://t.me/recplaylive_official
- Создатель: https://t.me/recplay_official (@recplay_official)
- GitHub: https://github.com/Pavel-Hursky
