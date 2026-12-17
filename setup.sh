#!/bin/bash
# Ставит бесплатные компоненты и скачивает модели.
#   ./setup.sh                      — Whisper large-v3 (2.9 ГБ, самая точная) + qwen3:8b (~5 ГБ)
#   ./setup.sh large-v3-turbo       — докачать быструю модель (1.5 ГБ), переключать в меню
#   ./setup.sh large-v3 qwen3:14b   — модель для промптов посильнее (~9 ГБ, лучше от 24 ГБ памяти)
set -euo pipefail

WHISPER_MODEL="${1:-large-v3}"
OLLAMA_MODEL="${2:-qwen3:8b}"

if ! command -v brew >/dev/null 2>&1; then
    echo "Нужен Homebrew: https://brew.sh — установите его и запустите скрипт снова."
    exit 1
fi

echo "==> Устанавливаю whisper.cpp и Ollama через Homebrew"
brew install whisper-cpp ollama

if ! command -v whisper-server >/dev/null 2>&1; then
    echo "!! После установки не нашёлся whisper-server. Проверьте: ls \"\$(brew --prefix whisper-cpp)/bin\""
    echo "   и укажите полный путь в config.json → whisperServerPath."
fi

MODEL_DIR="$HOME/Library/Application Support/SesYaz/models"
mkdir -p "$MODEL_DIR"
FILE="$MODEL_DIR/ggml-$WHISPER_MODEL.bin"
if [[ -f "$FILE" ]]; then
    echo "==> Модель Whisper уже есть: $FILE"
else
    echo "==> Скачиваю модель Whisper ggml-$WHISPER_MODEL.bin"
    curl -L --fail -C - -o "$FILE.part" \
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$WHISPER_MODEL.bin"
    mv "$FILE.part" "$FILE"
fi

echo "==> Запускаю Ollama как фоновый сервис"
brew services start ollama
sleep 3

echo "==> Скачиваю модель для промптов: $OLLAMA_MODEL"
ollama pull "$OLLAMA_MODEL"

echo
echo "Готово."
echo "Модель Whisper: $FILE"
echo "Переключать модели можно в меню SəsYaz: «Модель распознавания» и «Модель для промптов»."
