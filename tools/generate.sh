#!/usr/bin/env bash
# Ergonomic CLI wrapper for anima-cpu optimized for Linux x86_64 CPU VMs (including Debian 12 / Sapphire Rapids).
# Automatically selects bin-fast/sd-cli when available, prevents concurrent sd-cli runs via flock,
# handles LoRA auto-conversion and SnapRef caching, and supports hq (default) / fast / quality / hires presets.
#
# usage:
#   bash tools/generate.sh -p "1girl, solo, ..." -o /path/to/out.png
#   bash tools/generate.sh -p "..." --preset fast -s 123 -o out.png
#   bash tools/generate.sh -p "..." --ref /path/to/char.png --snapref-mode char -o out.png
#   bash tools/generate.sh -p "..." --lora /path/to/char.safetensors --lora-weight 0.8 -o out.png
set -euo pipefail

DEST="${ANIMA_HOME:-$HOME/anima}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROMPT=""
NEG_PROMPT=""
OUTPUT=""
PRESET="hq"
WIDTH=""
HEIGHT=""
STEPS=""
CFG_SCALE="1"
SEED="42"
THREADS="$(nproc 2>/dev/null || echo 2)"
SAMPLER="euler"
SCHEDULER="beta"
HIRES=0
HIRES_W=""
HIRES_H=""
HIRES_SIGMAS=""
FULL_VAE=""
VAE_TILING=""
VAE_TILE_OVERLAP=""
REF_IMG=""
SNAPREF_STRENGTH="1.0"
SNAPREF_MODE=""
LORA_PATH=""
LORA_WEIGHT="0.6"
EXTRA_ARGS=()

fail() { printf 'anima-cpu generate: %s\n' "$1" >&2; exit 1; }
say() { printf '%s\n' "$1" >&2; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    -p|--prompt) PROMPT="$2"; shift 2 ;;
    -n|--negative-prompt) NEG_PROMPT="$2"; shift 2 ;;
    -o|--output) OUTPUT="$2"; shift 2 ;;
    --preset) PRESET="$2"; shift 2 ;;
    -W|--width) WIDTH="$2"; shift 2 ;;
    -H|--height) HEIGHT="$2"; shift 2 ;;
    --steps) STEPS="$2"; shift 2 ;;
    --cfg-scale) CFG_SCALE="$2"; shift 2 ;;
    -s|--seed) SEED="$2"; shift 2 ;;
    -t|--threads) THREADS="$2"; shift 2 ;;
    --sampling-method) SAMPLER="$2"; shift 2 ;;
    --scheduler) SCHEDULER="$2"; shift 2 ;;
    --hires) HIRES=1; shift ;;
    --hires-width) HIRES_W="$2"; shift 2 ;;
    --hires-height) HIRES_H="$2"; shift 2 ;;
    --hires-sigmas) HIRES_SIGMAS="$2"; shift 2 ;;
    --full-vae) FULL_VAE=1; shift ;;
    --tae|--fast-vae) FULL_VAE=0; shift ;;
    --vae-tiling) VAE_TILING=1; shift ;;
    --no-vae-tiling) VAE_TILING=0; shift ;;
    --vae-tile-overlap) VAE_TILE_OVERLAP="$2"; shift 2 ;;
    -r|--ref) REF_IMG="$2"; shift 2 ;;
    --snapref-strength) SNAPREF_STRENGTH="$2"; shift 2 ;;
    --snapref-mode) SNAPREF_MODE="$2"; shift 2 ;;
    --lora) LORA_PATH="$2"; shift 2 ;;
    --lora-weight) LORA_WEIGHT="$2"; shift 2 ;;
    --) shift; EXTRA_ARGS+=("$@"); break ;;
    -h|--help)
      sed -n '2,11p' "${BASH_SOURCE[0]}"
      exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

[ -n "$PROMPT" ] || fail "missing required --prompt / -p"

# Apply preset defaults (explicit flags override preset)
case "$PRESET" in
  hq)
    WIDTH="${WIDTH:-512}"
    HEIGHT="${HEIGHT:-768}"
    STEPS="${STEPS:-12}"
    HIRES=1
    HIRES_W="${HIRES_W:-1024}"
    HIRES_H="${HIRES_H:-1536}"
    HIRES_SIGMAS="${HIRES_SIGMAS:-0.8,0.4,0.0}"
    FULL_VAE="${FULL_VAE:-1}"
    VAE_TILING="${VAE_TILING:-$FULL_VAE}"
    VAE_TILE_OVERLAP="${VAE_TILE_OVERLAP:-0.25}"
    ;;
  fast)
    WIDTH="${WIDTH:-512}"
    HEIGHT="${HEIGHT:-512}"
    STEPS="${STEPS:-4}"
    HIRES_SIGMAS="${HIRES_SIGMAS:-0.8,0.0}"
    FULL_VAE="${FULL_VAE:-0}"
    VAE_TILING="${VAE_TILING:-0}"
    ;;
  quality)
    WIDTH="${WIDTH:-512}"
    HEIGHT="${HEIGHT:-768}"
    STEPS="${STEPS:-8}"
    HIRES_SIGMAS="${HIRES_SIGMAS:-0.8,0.0}"
    FULL_VAE="${FULL_VAE:-0}"
    VAE_TILING="${VAE_TILING:-0}"
    ;;
  hires)
    WIDTH="${WIDTH:-416}"
    HEIGHT="${HEIGHT:-608}"
    STEPS="${STEPS:-4}"
    HIRES=1
    HIRES_W="${HIRES_W:-832}"
    HIRES_H="${HIRES_H:-1216}"
    HIRES_SIGMAS="${HIRES_SIGMAS:-0.8,0.0}"
    FULL_VAE="${FULL_VAE:-0}"
    VAE_TILING="${VAE_TILING:-0}"
    ;;
  *) fail "unknown preset '$PRESET' (use hq, fast, quality, or hires)" ;;
esac

# Pick best engine: prefer bin-fast when present and compatible
SD_CLI=""
if [ -x "$DEST/bin-fast/sd-cli" ]; then
  if [ ! -f "$DEST/bin-lowmem/.sd-tag" ] || cmp -s "$DEST/bin-fast/.sd-tag" "$DEST/bin-lowmem/.sd-tag" 2>/dev/null; then
    SD_CLI="$DEST/bin-fast/sd-cli"
  fi
fi
if [ -z "$SD_CLI" ] && [ -x "$DEST/bin-lowmem/sd-cli" ]; then
  SD_CLI="$DEST/bin-lowmem/sd-cli"
fi
[ -n "$SD_CLI" ] || fail "sd-cli not found in $DEST (run install.sh first)"

for f in anima-q4.gguf qwen3-q4.gguf vae.safetensors taew.safetensors; do
  [ -f "$DEST/$f" ] || fail "missing model $DEST/$f (run install.sh first)"
done

# Default output path (never overwrite an existing default file)
mkdir -p "$DEST/outputs" "$DEST/loras" "$DEST/refs"
if [ -z "$OUTPUT" ]; then
  OUTPUT="$DEST/outputs/anima_$(date +%Y%m%d_%H%M%S)_s${SEED}.png"
fi
case "$OUTPUT" in
  /*) ;;
  *) OUTPUT="$(pwd)/$OUTPUT" ;;
esac
mkdir -p "$(dirname "$OUTPUT")"

# Optional LoRA auto-conversion
if [ -n "$LORA_PATH" ]; then
  [ -f "$LORA_PATH" ] || fail "LoRA file not found: $LORA_PATH"
  CONV_LORA=$(python3 "$SCRIPT_DIR/convert_lora.py" --auto "$LORA_PATH" "$DEST/loras")
  LORA_REL="${CONV_LORA#$DEST/loras/}"
  LORA_NAME="${LORA_REL%.safetensors}"
  if [[ "$PROMPT" != *"<lora:"* ]]; then
    PROMPT="$PROMPT, <lora:${LORA_NAME}:${LORA_WEIGHT}>"
  fi
  say "using LoRA: $LORA_NAME (weight $LORA_WEIGHT)"
fi

# Build sd-cli arguments
CMD=(
  "$SD_CLI"
  --diffusion-model anima-q4.gguf
  --llm qwen3-q4.gguf
  --vae vae.safetensors
  --lora-model-dir loras
  --mmap
  --attn-type flash
  -p "$PROMPT"
  -W "$WIDTH" -H "$HEIGHT"
  --steps "$STEPS"
  --cfg-scale "$CFG_SCALE"
  --sampling-method "$SAMPLER"
  --scheduler "$SCHEDULER"
  -s "$SEED"
  -t "$THREADS"
  -o "$OUTPUT"
)

if [ "$FULL_VAE" != 1 ]; then
  CMD+=(--taesd taew.safetensors)
fi

if [ "$VAE_TILING" = 1 ]; then
  CMD+=(--vae-tiling)
  if [ -n "$VAE_TILE_OVERLAP" ]; then
    CMD+=(--vae-tile-overlap "$VAE_TILE_OVERLAP")
  fi
fi

if [ -n "$NEG_PROMPT" ]; then
  CMD+=(-n "$NEG_PROMPT")
fi

if [ "$HIRES" = 1 ]; then
  CMD+=(--hires --hires-width "${HIRES_W:-1024}" --hires-height "${HIRES_H:-1536}" --hires-sigmas "${HIRES_SIGMAS:-0.8,0.4,0.0}")
fi

ENV_PREFIX=()
if [ -n "$REF_IMG" ]; then
  [ -f "$REF_IMG" ] || fail "reference image not found: $REF_IMG"
  [ -f "$DEST/snapref_v3.safetensors" ] || fail "snapref_v3.safetensors missing (run install.sh --snapref)"
  mkdir -p "$DEST/refs/cache"
  case "$REF_IMG" in
    /*) ;;
    *) REF_IMG="$(pwd)/$REF_IMG" ;;
  esac
  ENV_PREFIX+=(SD_SNAPREF_CACHE="$DEST/refs/cache")
  CMD+=(-r "$REF_IMG" --snapref snapref_v3.safetensors --snapref-strength "$SNAPREF_STRENGTH")
  if [ -n "$SNAPREF_MODE" ]; then
    CMD+=(--snapref-mode "$SNAPREF_MODE")
  fi
fi

if [ "${#EXTRA_ARGS[@]}" -gt 0 ]; then
  CMD+=("${EXTRA_ARGS[@]}")
fi

# Prevent concurrent sd-cli executions from competing for RAM/CPU
LOCKFILE="$DEST/.sd-cli.lock"
exec 9>"$LOCKFILE"
if command -v flock >/dev/null 2>&1; then
  flock 9
fi

VAE_LABEL="taew"
[ "$FULL_VAE" = 1 ] && VAE_LABEL="full-vae"
say "engine: $SD_CLI | preset: $PRESET | size: ${WIDTH}x${HEIGHT} | steps: $STEPS | cfg: $CFG_SCALE | vae: $VAE_LABEL | threads: $THREADS | seed: $SEED"
cd "$DEST"
if [ "${#ENV_PREFIX[@]}" -gt 0 ]; then
  env "${ENV_PREFIX[@]}" "${CMD[@]}"
else
  "${CMD[@]}"
fi
say "saved: $OUTPUT"
