[← Time Back](../README.md)

# Встроенный Python для macOS

Приложение и пользовательский агент запускают CPython из `Contents/Resources/python` с параметрами `-I -B`. На компьютере с собранным приложением не требуется отдельно устанавливать Python, Homebrew или Xcode.

## Сборка

Для сборки нужны инструменты командной строки Xcode, Python 3.9+ и rsync. Версия CPython, ссылка на архив проекта `python-build-standalone` и контрольная сумма SHA-256 для каждой архитектуры заданы в [python-runtime.json](python-runtime.json).

Из корня репозитория на Mac с Apple Silicon выполни

```sh
mkdir -p build
archive="$PWD/build/python-arm64.tar.gz"
url="$(python3 -c 'import json; print(json.load(open("native/python-runtime.json"))["arm64"]["url"])')"
curl --fail --location --output "$archive" "$url" &&
  TIMEBACK_PYTHON_ARCHIVE="$archive" ARCH=arm64 /bin/bash native/build.sh "$PWD/build"
```

Сборщик не перезаписывает существующий пакет `build/Time Back.app`. Для следующей сборки укажи другой выходной каталог. Если архив уже загружен, передай его абсолютный путь в `TIMEBACK_PYTHON_ARCHIVE`.

[Сценарий упаковки](bundle_python.py) сверяет контрольную сумму, проверяет пути зависимостей Mach-O и подписывает встроенные библиотеки. В пакете остаются стандартная библиотека и лицензии. Инструменты pip и setuptools исключаются.

По умолчанию [build.sh](build.sh) использует локальную подпись без нотариального заверения Apple. Для своей подписи задай `TIMEBACK_SIGN_IDENTITY`.

## Проверка готового пакета

```sh
resources="$PWD/build/Time Back.app/Contents/Resources"
env -i PATH=/usr/bin:/bin "$resources/python/bin/python3" -I -B \
  native/smoke_runtime.py "$resources"
codesign --verify --deep --strict "build/Time Back.app"
```

[Тест](smoke_runtime.py) проверяет расположение интерпретатора и модулей, доступность SQLite и SSL, импорт счётчика и установщика браузерного расширения. Он не регистрирует службы, не открывает сетевой порт и не меняет настройки пользователя.

## Дополнительное расширение Safari

Обычная сборка не обменивается данными через App Group. Если задана `TIMEBACK_APP_GROUP`, сборщик указывает эту группу в `Info.plist` и правах приложения и пользовательского агента. Системная сетевая служба не получает доступа к контейнеру. Для работы расширения потребуются соответствующие права и подписи всех участников обмена.

[Исходники и настройка экспериментального расширения Safari](../browser/safari/README.md)
