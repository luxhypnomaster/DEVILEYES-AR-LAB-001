# Сборка

| Компонент | Версия |
| --- | --- |
| Godot CLI | 4.3.stable.official.77dcf97d8 |
| Godot Android Library | org.godotengine:godot:4.3.0.stable |
| OpenCV Android | org.opencv:opencv:4.11.0 |
| Gradle / AGP | 8.7 / 8.5.2 |
| JDK | Temurin 17.0.13+11 |
| Android SDK | platform 34, Build Tools 34.0.0, cmdline-tools 12.0 |
| Android min / target | 26 / 34 |
| ABI выдачи | arm64-v8a |
| Рендерер | GL Compatibility |

Установите эти версии через официальные дистрибутивы и SDK Manager. Задайте JAVA_HOME и ANDROID_HOME. Команду Godot можно передать в GODOT, Gradle — в GRADLE. При первом запуске сборка загружает зависимости из Google Maven и Maven Central. Runtime APK работает без сети. Сборка использует Android debug signing текущего окружения. Для обновления debug APK поверх предыдущего требуется тот же отладочный сертификат.

~~~sh
sdkmanager 'platforms;android-34' 'build-tools;34.0.0' 'platform-tools'
sdkmanager --licenses
GODOT=/path/to/godot-4.3 GRADLE=/path/to/gradle-8.7/bin/gradle scripts/build-android.sh
cd build && sha256sum -c SHA256SUMS
adb install /absolute/path/to/DEVILEYES-AR-LAB-001/build/DEVILEYES-AR-LAB-001-debug.apk
~~~

Сценарий импортирует проект Godot, экспортирует его ресурсы в Android assets, затем запускает AGP и выдаёт APK и AAR. Android использует официальные Maven AAR, поэтому не требует сборки C++ или установки NDK. Godot и OpenCV должны использовать один совместимый libc++_shared.so. При смене их версий повторите сравнение экспортируемых символов и тест запуска.

Для проверки JVM-математики выполните команды в [ACCEPTANCE](ACCEPTANCE.md). Для проверки PDF нужны Poppler, opencv-contrib-python-headless 4.11.0.86 и numpy 2.2.6. Рабочие файлы .godot, .gradle и build не входят в архив исходников.

## Источники и лицензии

- Godot Engine — MIT, см. [лицензию Godot 4.3](https://github.com/godotengine/godot/blob/4.3-stable/LICENSE.txt).
- OpenCV — Apache 2.0, см. [лицензию OpenCV 4.11](https://github.com/opencv/opencv/blob/4.11.0/LICENSE).
- Desktop JVM-проверка использует OpenPnP-упаковку OpenCV 4.9 и JSON-java 20240303. Они не входят в Android APK. [OpenPnP](https://github.com/openpnp/opencv) · [JSON-java](https://github.com/stleary/JSON-java)
- Исходные реперы предоставлены владельцем и проверены по SHA‑256 b91a414b8a00feb928a1cd4cbe44f99ca605c4d98ca31f17e7bed95bb77b0de3. Код и художественные файлы D_037 должны сохранять права владельца и собственные условия поставки.

В Android lint для модуля показательного APK отключена диагностика NotificationPermission, которую вызывает неиспользуемый OBB downloader из Godot AAR. Лаборатория загружает встроенные assets и запрашивает только CAMERA. Предупреждения линтера перечислены в протоколе сборки.
