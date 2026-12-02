Первый предварительный выпуск ApertureCue для Windows x64 и Ubuntu Linux x64.

- Открытие и сохранение проектов `.aperturecue.json`, правка Input и Output, Undo/Redo, маршрутизация слоёв и полноэкранный вывод на выбранный дисплей.
- Импорт PNG и локального видео. Проекторный кадр собирается в WebGL 2.
- Воспроизведение готового `.acshow` с видео и звуком, симуляцией DMX и ILDA по времени фильма.

Распакуйте соответствующий архив целиком и запустите `ApertureCue.exe` или `ApertureCue`. Предварительная сборка требует Swift runtime 6.4.2. Для Linux также нужны системные библиотеки Electron и настроенная песочница Chromium. Инструкции находятся в `START-HERE.md`.

Сборки проверены на виртуальных дисплеях Windows Server 2025 и Ubuntu 24.04. Проекты со сложными масками, mesh-деформациями, 3D и автоматизацией можно открыть и сохранить. Для показа таких сцен экспортируйте `.acshow` в полной версии редактора. Инсталляторы, подпись Windows, физические устройства и воспроизведение с USB на проекторе остаются открытыми.

[Исходный коммит](https://github.com/aborokhvostov/ApertureCue/tree/8cec0317562652d4e48a9f65e6d9038ba135b81b) · [Запуск и границы](https://github.com/aborokhvostov/ApertureCue/blob/8cec0317562652d4e48a9f65e6d9038ba135b81b/docs/desktop-port.md) · [Windows и Linux CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/46978712595).
