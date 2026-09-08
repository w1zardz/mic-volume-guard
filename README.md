# Mic Volume Guard — Microphone Volume Locker for Windows 10 / 11

**Locks the volume of every microphone at 100% and reverts any change instantly.**
Блокировка громкости микрофона в Windows: держит **все** микрофоны на 100% и мгновенно возвращает уровень, если его кто-то сбросил.

[![Test on Windows](https://github.com/w1zardz/mic-volume-guard/actions/workflows/test.yml/badge.svg)](https://github.com/w1zardz/mic-volume-guard/actions/workflows/test.yml)
[![Windows 10 | 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6?logo=windows)](https://github.com/w1zardz/mic-volume-guard)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)](https://github.com/w1zardz/mic-volume-guard)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![No dependencies](https://img.shields.io/badge/dependencies-none-brightgreen)](https://github.com/w1zardz/mic-volume-guard)

**Website / Сайт:** [w1zardz.github.io/mic-volume-guard](https://w1zardz.github.io/mic-volume-guard/) · [русская страница](https://w1zardz.github.io/mic-volume-guard/ru/)

> Your microphone volume keeps changing by itself? Discord, Zoom, Teams, Skype, OBS, a game or an audio driver drops it to 40%, 62% or 0% every time you join a call? This tool locks it and puts it back **within milliseconds** — for **every** recording device on the machine, not just the default one.

---

## Table of contents

- [What it does](#what-it-does)
- [Why volume locking beats a polling script](#why-volume-locking-beats-a-polling-script)
- [Install (30 seconds)](#install-30-seconds)
- [Usage](#usage)
- [How it works](#how-it-works)
- [Русская версия / Russian](#русская-версия--microphone-volume-locker-для-windows)
- [FAQ](#faq)
- [Troubleshooting](#troubleshooting)
- [Comparison with similar projects](#comparison-with-similar-projects)
- [Uninstall](#uninstall)
- [License](#license)

---

## What it does

- **Locks every microphone**, not only the default one — USB headset, laptop array mic, webcam mic, capture card, virtual cable, Bluetooth headset. All of them.
- **Event-driven**: subscribes to the Windows Core Audio (WASAPI) volume notifications. When something changes the level, the change is reverted in milliseconds.
- **Low idle CPU**: both threads wait for events; a configurable safety rescan runs every 30 seconds. No half-second log polling or redundant worker timer.
- **Auto-detects new devices**: plug in a headset and it is locked immediately, without a restart.
- **Runs in the background at logon**: hidden scheduled task, no console window, no tray icon, no admin rights.
- **Zero dependencies**: pure PowerShell + inline C# COM interop. No Python, no .NET SDK, no NuGet, no pip, no installer.
- **Optional unmute keeper**: `-Unmute` also prevents anything from muting the microphone.
- **Custom target**: lock at 100% (default) or at any level you want with `-Target 85`.

## Why volume locking beats a polling script

A typical "set mic to 100" script runs `while ($true) { set volume; sleep 1 }`. That means:

| | Polling loop | **Mic Volume Guard (event-driven)** |
|---|---|---|
| Reaction time | up to 1000 ms | **event-driven; depends on the driver and system load** |
| Background checks | 86 400/day | **2 880/day by default; 0 with `-RescanSeconds 0`** |
| New USB microphone | only after the next full rescan | **instantly (device notification)** |
| Fights the driver | overwrites even when nothing changed | writes only when the value actually differs |
| Slider in Windows UI | visibly jumps back after a delay | snaps back before you release the mouse |

## Install (30 seconds)

> Russian step-by-step guide: [УСТАНОВКА.md](УСТАНОВКА.md)

1. **Download** the repository: [Download ZIP](https://github.com/w1zardz/mic-volume-guard/archive/refs/heads/master.zip) and extract it anywhere (e.g. `C:\Tools\mic-volume-guard`).
2. **Run `Install.bat`** (double click). No administrator rights needed.
3. Done. All microphones are locked at 100% and the locker starts with Windows.

Or from PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1
```

Lock at a different level and keep the mic unmuted:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1 -Target 100 -Unmute
```

> **Note:** keep the folder where it is — the scheduled task points at that path.

## Usage

| Command | What it does |
|---|---|
| `Install.bat` | Installs the background locker (starts at every logon). |
| `Uninstall.bat` | Stops the locker and removes the scheduled task. |
| `Status.bat` | Prints every recording device with its current volume. |
| `MicVolumeGuard.ps1` | Runs the locker in the foreground (close the window or run `Uninstall.bat` to stop). |
| `MicVolumeGuard.ps1 -Once` | Sets every microphone to the target once and exits. |
| `MicVolumeGuard.ps1 -Target 85` | Locks at 85% instead of 100%. |
| `MicVolumeGuard.ps1 -Unmute` | Also keeps every microphone unmuted. |
| `MicVolumeGuard.ps1 -RescanSeconds 0` | Disables the safety re-scan (pure event mode). |

Example output of `Status.bat`:

```
Microphone                                   Volume State
----------                                   ------ -----
Microphone (HyperX QuadCast S)               100%   on
Microphone Array (Realtek(R) Audio)          100%   on
Microphone (NVIDIA Broadcast)                100%   on
```

Log file: `%LOCALAPPDATA%\MicVolumeGuard\MicVolumeGuard.log`

```
2026-09-07 14:02:11  Mic Volume Guard started. Target: 100%. Unmute: False. Safety rescan: 30s. PID 8124.
2026-09-07 14:02:11  locked: Microphone (HyperX QuadCast S)
2026-09-07 14:02:11  locked: Microphone Array (Realtek(R) Audio)
2026-09-07 14:07:43  reverted Microphone (HyperX QuadCast S): 62% -> 100%
```

## How it works

1. `IMMDeviceEnumerator.EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)` enumerates every active recording endpoint.
2. For each endpoint, `IMMDevice.Activate(IID_IAudioEndpointVolume)` gives the volume interface, and `RegisterControlChangeNotify` installs a callback.
3. When anything changes the level, Windows calls `IAudioEndpointVolumeCallback.OnNotify`. The callback only queues the device id — it never calls back into COM from the notification thread (that would deadlock).
4. A background worker thread reads the queue and calls `SetMasterVolumeLevelScalar(target)` with **our own event-context GUID**. Notifications carrying that GUID are ignored, so the locker never fights itself in an infinite loop.
5. `IMMNotificationClient` catches devices being added, removed, enabled or disabled, and re-hooks the endpoint list.
6. A safety re-scan every 30 seconds covers exotic drivers that change the level without firing a notification.
7. Levels are enforced immediately at startup and after new devices are discovered. Pending events are coalesced per device to keep noisy drivers from growing the work queue indefinitely.
8. The hidden launcher waits for PowerShell. A failed audio worker terminates the host, and the launcher restarts it after one second, backing off to at most one minute after repeated failures. This also covers runs for which Task Scheduler's retry does not occur; restart-on-failure remains enabled as a fallback. Upgrades stop legacy detached processes from the previous installation.

All of it is a single self-contained PowerShell file with inline C# — nothing is compiled or downloaded at install time.

---

## Русская версия — Microphone Volume Locker для Windows

### Проблема

Громкость микрофона в Windows 10 / 11 **сама сбрасывается**: то 62%, то 40%, то 0%. Виноваты обычно Discord, Zoom, Skype, Microsoft Teams, OBS, игры, драйвер Realtek / NVIDIA Broadcast или галка «Разрешить приложениям использовать монопольный режим». Ставишь 100 — через полчаса опять тихо, и тебя никто не слышит.

### Решение

**Mic Volume Guard** — фоновый локер громкости микрофона. Он подписывается на системные события звука (Core Audio / WASAPI) и **мгновенно возвращает 100%** любому микрофону, который кто-то попытался прикрутить. Работает **со всеми** записывающими устройствами сразу, а не только с текущим по умолчанию.

### Возможности

- Держит на 100% **все микрофоны**: USB-гарнитура, встроенный массив ноутбука, микрофон веб-камеры, виртуальный кабель, Bluetooth-наушники.
- Обработка событий без частого опроса: потоки спят между событиями, дополнительная проверка устройств — раз в 30 секунд. Скорость реакции зависит от драйвера и нагрузки.
- Новое устройство воткнули — оно **автоматически** попадает под замок, перезапуск не нужен.
- Автостарт при входе в Windows, **без окна консоли** и **без прав администратора**.
- Никаких зависимостей: чистый PowerShell, ничего ставить не надо.
- Опция `-Unmute` дополнительно не даёт замьютить микрофон.
- Уровень настраивается: `-Target 85`, если 100% нужно не всегда.

### Установка

📄 **Подробная пошаговая инструкция с разбором типовых проблем: [УСТАНОВКА.md](УСТАНОВКА.md)**

1. Скачать репозиторий: [Download ZIP](https://github.com/w1zardz/mic-volume-guard/archive/refs/heads/master.zip), распаковать в любую папку (например `C:\Tools\mic-volume-guard`).
2. Запустить **`Install.bat`** двойным кликом. Права администратора не нужны.
3. Всё. Микрофоны залочены на 100%, локер стартует вместе с Windows.

Другой уровень и защита от мьюта:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1 -Target 100 -Unmute
```

> Папку после установки **не переносить** — задача в планировщике ссылается на этот путь.

### Команды

| Файл / команда | Что делает |
|---|---|
| `Install.bat` | Ставит фоновый локер с автозапуском. |
| `Uninstall.bat` | Полностью удаляет локер и задачу планировщика. |
| `Status.bat` | Показывает все микрофоны и их текущую громкость. |
| `MicVolumeGuard.ps1 -Once` | Разово выставить 100% и выйти. |
| `MicVolumeGuard.ps1 -Target 85` | Залочить на 85%. |

Лог: `%LOCALAPPDATA%\MicVolumeGuard\MicVolumeGuard.log`

### Удаление

Запустить `Uninstall.bat` — задача из планировщика удалится, процесс завершится, лог будет вычищен.

---

## FAQ

**Does it need administrator rights?**
No. Volume is a per-user setting, and the scheduled task runs as the current user.

**Does it work with Discord / Zoom / Teams / OBS / games?**
Yes. Whatever changes the level — an app, a driver, the Windows slider — the level is put back. Applications that use their own internal gain (Discord "Input Volume" slider inside the app) are a separate setting and are not affected: this tool locks the **Windows device volume**.

**Will it fight me if I want to lower the volume on purpose?**
Yes — that is the point of a locker. Run `Uninstall.bat`, or install with a different `-Target`.

**Does it work with Bluetooth headsets?**
Yes. When the headset connects, the device notification fires and the endpoint is locked automatically.

**Is 100% microphone volume bad for audio quality?**
100% is the normal maximum of the digital gain and is what most guides recommend. Distortion usually comes from **Microphone Boost** (+10/+20/+30 dB), which this tool never touches.

**Does it also lock speaker / output volume?**
No, by design it only touches capture (recording) endpoints. That keeps the behaviour predictable.

**How much RAM / CPU does it use?**
One PowerShell process plus a small hidden script host. Memory and CPU depend on the Windows/.NET version and drivers. Both guard threads wait between events, with a safety rescan every 30 seconds by default. The optional hardware test reports measured CPU time and working set on your machine.

**Is it safe? Any telemetry?**
No network access at all. The guard is plain, readable PowerShell: [`src/MicVolumeGuard.ps1`](src/MicVolumeGuard.ps1).

## Regression tests

Run `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-Guard.ps1` to check syntax, C# compilation, hidden-launcher recovery and retry backoff, scoped process cleanup, and worker-failure reporting. These tests also run in GitHub Actions.

Add `-Hardware` to verify immediate startup enforcement, event-based restoration with the safety timer disabled, unchanged mute state, single-instance behavior, and idle resource usage on real microphones. Stop any installed guard first. This test briefly changes **all active microphone volumes** and leaves them at **100%**; it does not change mute.

## Troubleshooting

**The volume still drops for a fraction of a second.**
Expected — Windows applies the change, the callback fires, we revert it. The dip lasts milliseconds and is not audible.

**The volume keeps flipping back and forth.**
Some drivers re-assert their own level. Check the log: if you see `reverted` several times per second for the same device, the driver is fighting. Disable *Sound → Recording → your mic → Advanced → "Allow applications to take exclusive control of this device"*.

**Volume drops only when a call starts.**
That is Windows communications ducking, not an app. *Control Panel → Sound → Communications → "Do nothing"*.

**The script does not start after logon.**
Open Task Scheduler, find `MicVolumeGuard`, check "Last Run Result". Make sure the folder was not moved after install. Re-run `Install.bat` to fix the path.

**`running scripts is disabled on this system`.**
Use the provided `.bat` files — they pass `-ExecutionPolicy Bypass` for the single process without changing any system policy.

## Comparison with similar projects

| Project | Language | All mics at once | Event-driven | Background service | Dependencies |
|---|---|---|---|---|---|
| **Mic Volume Guard** | PowerShell + inline C# | **yes** | **yes** | **yes (scheduled task)** | **none** |
| [felipecrs/volume-locker](https://github.com/felipecrs/volume-locker) | C# / .NET | configurable per device | yes | yes | .NET runtime |
| [dillacorn/VolLockTray](https://github.com/dillacorn/VolLockTray) | AutoHotkey | selected device | polling | tray app | AHK runtime |
| [wolfinabox/Windows-Mic-Volume-Locker](https://github.com/wolfinabox/Windows-Mic-Volume-Locker) | Python | selected device | yes (pycaw) | manual | Python + pycaw |
| [Abeelha/windows-mic-lock](https://github.com/Abeelha/windows-mic-lock) | PowerShell | default device | polling | manual | none |

If you need a tray icon and per-device profiles, `volume-locker` is excellent. If you want **every** microphone pinned at 100% with zero setup and zero dependencies, use this one.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1
```

or double-click `Uninstall.bat`. Removes the scheduled task, stops the process and deletes the log directory.

## Keywords

microphone volume locker Windows, lock mic volume, mic volume keeps changing Windows 11, microphone volume resets itself, set microphone to 100 permanently, prevent apps from changing microphone volume, Discord lowers my mic volume, Teams changes microphone level, Zoom mic volume drops, Realtek microphone volume resets, fix microphone volume automatically, WASAPI volume lock, Core Audio endpoint volume, PowerShell microphone script, background mic volume watcher —
блокировка громкости микрофона, громкость микрофона сбрасывается сама, микрофон убавляется сам windows 11, зафиксировать громкость микрофона, как поставить микрофон на 100 навсегда, программа для фиксации громкости микрофона, скайп меняет громкость микрофона, дискорд убавляет микрофон, реалтек сбрасывает громкость микрофона.

## License

MIT — see [LICENSE](LICENSE).
