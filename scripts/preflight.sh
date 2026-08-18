#!/usr/bin/env bash
# Подготовка MacBook Air к работе без интернета.
# ЗАПУСКАТЬ ДОМА, ПОКА ЕСТЬ WI-FI. В самолёте будет уже поздно.
set -euo pipefail
cd "$(dirname "$0")/.."

say(){ printf "\n\033[36m▸ %s\033[0m\n" "$1"; }

say "1/5 Инструменты командной строки Apple"
xcode-select -p >/dev/null 2>&1 || xcode-select --install || true

say "2/5 Homebrew + системные зависимости"
if ! command -v brew >/dev/null; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
brew install python@3.11 ffmpeg deno node || true

say "3/5 Claude Code (обязательно залогиниться ДО вылета)"
if ! command -v claude >/dev/null; then
  npm install -g @anthropic-ai/claude-code
fi
echo "После установки один раз выполни:  claude   → войти в аккаунт."

say "4/5 Виртуальное окружение + колёса для оффлайн-переустановки"
python3 -m venv .venv
# shellcheck disable=SC1091
source .venv/bin/activate
pip install --upgrade pip
pip install --pre -r requirements.txt
pip download --pre -r requirements.txt -d wheelhouse
echo "wheelhouse/: $(ls wheelhouse | wc -l | tr -d ' ') пакетов — хватит, чтобы пересобрать окружение без сети."

say "5/5 Проверка"
python -c "import flask, flask_cors, yt_dlp; print('python-зависимости ок')"
ffmpeg -version | head -1
deno --version | head -1

cat <<'TXT'

Готово. В самолёте:
  • оффлайн-стенд для ТЗ:  open prototype/simulator.html
  • локальный сервер:      source .venv/bin/activate && python server.py   (откроется на :5000,
    интерфейс работает, но скачивание без сети падать будет — это нормально)
  • Claude Code:           claude   (нужен интернет; на борту работает даже медленный Wi-Fi,
    трафика уходит мало — это текст)
TXT
