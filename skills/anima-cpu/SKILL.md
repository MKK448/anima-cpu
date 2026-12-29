---
name: anima-cpu
description: Generate Anima illustrations on the CPU alone with stable-diffusion.cpp in this Linux x86_64 VM (Debian 12 glibc 2.36, Intel Xeon Sapphire Rapids AVX-512 VNNI/BF16, 2 vCPU, 7.8 GB RAM). Covers automatic setup and native AVX-512 build, hq (default) / fast / quality / hires image generation via tools/generate.sh, converting and applying character LoRAs (sd-scripts or ComfyUI format), and drawing the character of a reference picture without a LoRA (SnapRef). Use when asked to draw or generate an illustration with Anima, use anima-cpu, draw with a character LoRA, or draw the character in a reference image (Animaで描いて, anima-cpuで生成, このLoRAで描いて, この画像の子を描いて). Not for GPU generation or generic non-Anima image generation unless requested.
---
# anima-cpu

Generate Anima illustrations locally on CPU using `stable-diffusion.cpp` (`sd-cli`) optimized for this VM environment (Debian 12 bookworm with glibc 2.36, Intel Xeon Platinum 8481C Sapphire Rapids with AVX-512 VNNI/BF16/VBMI, 2 cores, ~7 GB free RAM).

## When to Use

- The user explicitly asks to generate or draw an illustration using Anima or `anima-cpu`.
- The user provides a character LoRA (`.safetensors` in sd-scripts or ComfyUI format) and asks to draw with it.
- The user provides a reference image of a character and asks to draw that character in a new scene using SnapRef.

## Paths

| Purpose | Path |
|---|---|
| Forked repository | `${ANIMA_REPO_DIR:-$HOME/anima-cpu}` (`https://github.com/MKK448/anima-cpu`) |
| Engine and models | `${ANIMA_HOME:-$HOME/anima}` |
| Default outputs | `${ANIMA_HOME:-$HOME/anima}/outputs/` |
| Converted LoRAs | `${ANIMA_HOME:-$HOME/anima}/loras/` |
| Reference images | `${ANIMA_HOME:-$HOME/anima}/refs/` |

## Steps

### 1. Ensure Setup

Check if the fork and models are ready. Because this VM's shell may set `BASH_ENV` (which runs `cd /working_dir`), always prefix `bash` script invocations with `BASH_ENV=""` and use absolute paths.

```sh
REPO="${ANIMA_REPO_DIR:-$HOME/anima-cpu}"
if [ -d "$REPO/.git" ]; then
  git -C "$REPO" pull -q --ff-only || true
elif [ ! -f "$REPO/install.sh" ]; then
  git clone -q --depth 1 https://github.com/MKK448/anima-cpu "$REPO"
fi
BASH_ENV="" bash "$REPO/install.sh"
```

- On Debian 12 (glibc 2.36), `install.sh` automatically skips the Ubuntu 24.04 prebuilt binary (which requires glibc 2.38+), downloads and SHA256-verifies the 4 minimal models (~2 GB total), bootstraps `cmake` and `ninja` via `pip3 --user` if missing, and builds the native AVX-512 VNNI + BF16 fast engine (`bin-fast/sd-cli`).
- First-time setup takes ~1 minute for model downloads and ~12 to 18 minutes for compiling `sd-cli` on 2 vCPUs. Subsequent runs finish in a few seconds when already installed.
- If SnapRef (character from a reference image) is requested, run `BASH_ENV="" bash "$REPO/install.sh" --snapref` once to fetch `snapref_v3.safetensors` (764 MB).

### 2. Generate an Image

Use `tools/generate.sh`, which automatically selects `bin-fast/sd-cli`, sets `-t $(nproc)`, prevents concurrent runs via `flock`, and keeps all weights in RAM (0 blocks streamed on 7 GB free RAM).

Save the output directly into the conversation deliverable output directory (`<workspace>/artifacts/file_generation/ttl=63d/output/<descriptive_name>.png`) so you can present it to the user with `google:show_file`.

```sh
REPO="${ANIMA_REPO_DIR:-$HOME/anima-cpu}"
OUT="<workspace>/artifacts/file_generation/ttl=63d/output/<name>.png"

# Default hq preset: 512x768 -> 1024x1536, 12+2 steps, CFG 1, full VAE tiled (overlap 0.25) (~9.2 min on this VM)
BASH_ENV="" bash "$REPO/tools/generate.sh" \
  -p "<english booru/natural prompt>" \
  -s 42 \
  -o "$OUT"
```

Presets available in `tools/generate.sh`:

- `--preset hq` (**default**): two-stage `512x768` (12 steps) + `1024x1536` (2 hires steps, `--hires-sigmas 0.8,0.4,0.0`), `--cfg-scale 1`, full VAE (`vae.safetensors`) with `--vae-tiling --vae-tile-overlap 0.25` (~9.2 minutes on this VM).
- `--preset fast`: `512x512`, 4 steps, TAE (~36 seconds).
- `--preset quality`: `512x768`, 8 steps, TAE (~90 to 120 seconds).
- `--preset hires`: two-stage `416x608` (4 steps) + `832x1216` (1 hires step, `--hires-sigmas 0.8,0.0`), TAE (~75 to 95 seconds).

Useful options:

- `-s <seed>`: change seed (default `42`; use a different integer for a new variation).
- `-W <width> -H <height> --steps <n>`: custom resolution (multiples of 16, keep pixel count >= 512x512).
- `--full-vae` / `--tae`: force full VAE (`vae.safetensors`) or fast TAE (`taew.safetensors`).
- `--vae-tiling` / `--no-vae-tiling` and `--vae-tile-overlap <float>`: control VAE tiling.
- `-n "<negative prompt>"`: optional negative prompt (note: `--cfg-scale 1` by default ignores negative prompt unless `--cfg-scale` > 1).

After generation succeeds, call `google:show_file` on `$OUT` and never retouch the generated pixels.

### 3. Character LoRA (Optional)

Pass `--lora /path/to/char.safetensors` (and optionally `--lora-weight 0.6` or `0.8`) directly to `tools/generate.sh`. It automatically converts sd-scripts or ComfyUI LoRAs via `tools/convert_lora.py --auto` into `$ANIMA_HOME/loras/converted/` and injects `<lora:...:weight>` into the prompt if not already present. Include the LoRA's trigger word in `-p`.

### 4. Character from a Reference Image via SnapRef (Optional)

1. Run `BASH_ENV="" bash "$REPO/install.sh" --snapref` if `snapref_v3.safetensors` is not yet installed.
2. Copy the user's reference image unchanged to `$ANIMA_HOME/refs/<file>` (do not crop or resize).
3. Run `tools/generate.sh` with `-r "$ANIMA_HOME/refs/<file>"`:

```sh
BASH_ENV="" bash "$REPO/tools/generate.sh" \
  -p "<scene prompt without hair/eye/outfit details>" \
  --preset hires \
  -r "$HOME/anima/refs/<file>" \
  --snapref-strength 1.0 \
  -o "$OUT"
```

- Use `--snapref-mode char` to keep only the character and let the prompt control art style.
- Adjust `--snapref-strength` (`0.7` follows prompt more, `1.5` follows reference more; default `1.0`).
- SnapRef caches reference features in `$ANIMA_HOME/refs/cache/` automatically, making the second image onward faster.

## Gotchas

- **Always use `BASH_ENV=""` and absolute script paths**: this VM's `BASH_ENV` runs `cd /working_dir`, which breaks relative `bash ./script.sh` calls.
- **Run one generation at a time**: `tools/generate.sh` enforces this with `flock`, and never spawn parallel `sd-cli` processes.
- **Full VAE vs TAE**: `--preset hq` (default) uses full `vae.safetensors` with `--vae-tiling --vae-tile-overlap 0.25` for crisp lines without TAE blur (~4.4 min decode at 1024x1536). Faster presets (`fast`, `quality`, `hires`) use banded TAE decoding (`--vae-tiling` off) and finish in ~36–95s.
- **Do not use prebuilt Ubuntu 24.04 binaries on Debian 12**: they fail with `GLIBC_2.38 not found`; `install.sh` handles the native build automatically.
- **License**: Anima and SnapRef v3 weights are under the CircleStone Labs Non-Commercial License (models/LoRAs non-commercial; generated outputs may be used commercially).
