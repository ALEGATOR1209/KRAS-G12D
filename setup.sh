#!/usr/bin/env bash
# Build the project-root environment for the SBDD workflows and cache the model.
#
# RFD4-Proteina is installed from PyPI: the published wheel carries the Hydra
# configs, the .project-root marker and the monomer quickstart inputs, so the
# runtime itself needs no clone. The upstream checkout under deps/ is optional
# (--with-repo) and supplies the scripts/ the wheel omits — --with-of3 reads its
# scripts/oracle_artifacts.sh for the refolding-oracle artifact definitions.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$project_root"

KERNEL_NAME="sbdd-rfd4"
KERNEL_DISPLAY="Python (sbdd-rfd4: RFD4-Proteina)"

# Checkpoints, oracle images and other large downloads. Overridable from the
# environment; .env.local records whatever ends up here as DATA_PATH.
data_dir="${DATA_PATH:-$project_root/data/rfd4}"

# RFD4-Proteina's qualified runtime; see its docs/installation.rst. Packages that
# build against torch (tmol and friends) must see this exact version.
TORCH_PIN="torch==2.14.1"
# cu132 for a CUDA 13.x driver, cu126 for CUDA 12 (pair it with the all-cuda12
# extra in pyproject.toml). Check with: nvidia-smi | grep 'CUDA Version'
TORCH_BACKEND="cu132"

download_weights=true
with_benchmarks=false
skip_kernel=false
with_repo=false
with_of3=false
keep_repo=false
repo_cloned=false
for arg in "$@"; do
    case "$arg" in
        --skip-weights) download_weights=false ;;
        --with-benchmarks) with_benchmarks=true ;;
        --skip-kernel) skip_kernel=true ;;
        --with-repo) with_repo=true; keep_repo=true ;;
        --with-of3) with_of3=true; with_repo=true ;;
        --keep-repo) keep_repo=true ;;
        -h|--help)
            cat <<EOF
Usage: bash setup.sh [--skip-weights] [--with-benchmarks] [--skip-kernel]
                     [--with-repo] [--with-of3]

Creates .venv, installs the dependencies from pyproject.toml, registers the
"$KERNEL_DISPLAY" Jupyter kernel, seeds .env.local and caches the released
model from Hugging Face (about 1.7 GB).

  --skip-weights      environment only; cache the model later by re-running
  --with-benchmarks   also fetch the validation benchmark sets (~63 MB) into
                      data/benchmarks/ — the wheel packages only 'monomer'
  --skip-kernel       do not register a Jupyter kernel
  --with-repo         clone the upstream RFD4-Proteina checkout into deps/ and
                      keep it (reference docs, examples, and the scripts/ that
                      the wheel omits)
  --with-of3          fetch the OpenFold3 refolding oracle (~5 GB) into
                      \$DATA_PATH and record its paths in .env.local; needed for
                      any metrics_tags with *_refolding. Requires apptainer.
                      Clones the upstream repo for its artifact definitions and
                      removes it again afterwards unless --with-repo/--keep-repo.
  --keep-repo         keep a checkout --with-of3 cloned for its own use
EOF
            exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [[ "$(uname -s)" != Linux || "$(uname -m)" != x86_64 ]]; then
    echo "The CUDA 13 dependency profile supports Linux x86_64 only." >&2
    exit 1
fi

# ── 1. uv on the host, used only to build the venv ─────────────────────────
if ! command -v uv &>/dev/null; then
    echo ">>> Installing uv..."
    curl -LsSf https://astral.sh/uv/install.sh | UV_NO_MODIFY_PATH=1 sh
    source "$HOME/.local/bin/env"
fi
echo ">>> Host uv: $(uv --version)"

# ── 2. Python 3.12 venv (rfd4-proteina 0.0.3 requires >=3.12,<3.13) ────────
if [[ ! -d .venv ]]; then
    echo ">>> Creating .venv..."
    uv python install '>=3.12,<3.13'
    uv venv --python '>=3.12,<3.13'
else
    echo ">>> .venv already exists — reusing it."
fi
venv_python="$project_root/.venv/bin/python"

# ── 3. A uv new enough to know the cu132 torch backend ─────────────────────
# The host uv may predate it, so install one inside the venv and use that.
# This mirrors what RFD4-Proteina's own scripts/setup_venv.sh does.
uv pip install --python "$venv_python" "uv>=0.13.4"
venv_uv="$project_root/.venv/bin/uv"
echo ">>> Install uv: $("$venv_uv" --version)"

# ── 4. Dependencies, read from pyproject.toml ──────────────────────────────
echo ">>> Installing dependencies (several GB of CUDA wheels; this takes a while)..."
"$venv_uv" pip install \
    --python "$venv_python" \
    --build-constraint <(printf '%s\n' "$TORCH_PIN") \
    --torch-backend "$TORCH_BACKEND" \
    -r pyproject.toml
"$venv_uv" pip check --python "$venv_python"

# ── 5. Jupyter kernel for the notebooks ────────────────────────────────────
if [[ "$skip_kernel" == false ]]; then
    echo ">>> Registering Jupyter kernel..."
    if "$venv_python" -m ipykernel install --user \
        --name "$KERNEL_NAME" --display-name "$KERNEL_DISPLAY"; then
        echo ">>> Registered \"$KERNEL_DISPLAY\" — pick it in the kernel picker."
    else
        echo ">>> WARNING: kernel registration failed. Register it manually:" >&2
        echo "    $venv_python -m ipykernel install --user --name $KERNEL_NAME --display-name \"$KERNEL_DISPLAY\"" >&2
    fi
fi

# ── 6. Local settings ──────────────────────────────────────────────────────
# A wheel install reads .env.local from the working directory, so it belongs
# here at the project root (see rfproteina/utils/env.py).
# Written from scratch rather than from a template: the file is gitignored and
# machine-specific, so there is nothing to keep in sync with the repository.
if [[ ! -e .env.local && ! -e .env ]]; then
    (umask 077; cat > .env.local <<EOF
# Machine-specific settings for RFD4-Proteina. Generated by setup.sh.
# A variable exported in your shell overrides the same variable here.

# Checkpoints and oracle assets. The flow/AE weights come from Hugging Face by
# default (configs/inference.yaml pins hf_ckpt_path), so this only has to exist.
DATA_PATH=$data_dir

# Optional caches and credentials.
# HF_HOME=/path/to/hf-cache
# CCD_MIRROR_PATH=/path/to/ccd
# PDB_MIRROR_PATH=/path/to/pdb

# The refolding oracle's paths are appended by: bash setup.sh --with-of3
EOF
    )
    echo ">>> Created .env.local (DATA_PATH=$data_dir)."
elif [[ -e .env.local ]] && ! grep -q '^DATA_PATH=' .env.local; then
    printf '\nDATA_PATH=%s\n' "$data_dir" >> .env.local
    echo ">>> Added DATA_PATH to the existing .env.local."
else
    echo ">>> Keeping existing .env.local/.env."
fi
mkdir -p "$data_dir" "$project_root/runs"

# ── 7. Model weights ──────────────────────────────────────────────────────
# Resolve the repository and pinned revision from the *installed* config rather
# than hardcoding them, so the cached weights always match the wheel in .venv.
# Same two sed expressions as RFD4-Proteina's scripts/oracle_artifacts.sh
# resolve_hf_release, reading the config the wheel ships.
weights_ok=true
if [[ "$download_weights" == true || "$with_benchmarks" == true || "$with_of3" == true ]]; then
    if [[ ! -x "$project_root/.venv/bin/hf" ]]; then
        echo ">>> ERROR: .venv/bin/hf is missing; huggingface-hub did not install." >&2
        exit 1
    fi
    hf="$project_root/.venv/bin/hf"
fi

if [[ "$download_weights" == true ]]; then
    # Locate the packaged configs WITHOUT importing rfproteina: importing it pulls in
    # cuEquivariance, which prints a "GPU information: ..." banner to stdout that would
    # be captured here and corrupt the path. find_spec does not execute __init__.py.
    packaged_config="$("$venv_python" -c \
        'import importlib.util, pathlib; print(pathlib.Path(importlib.util.find_spec("rfproteina").origin).parent / "configs" / "inference.yaml")' \
        | tail -n 1)"
    hf_repo="$(sed -n 's/^hf_ckpt_path: *\([^ #]*\).*/\1/p' "$packaged_config")"
    hf_revision="$(sed -n 's/^hf_ckpt_revision: *\([^ #]*\).*/\1/p' "$packaged_config")"
    case "$hf_repo" in ""|null|"~") hf_repo="nvidia/RFD4-Proteina" ;; esac
    case "$hf_revision" in null|"~") hf_revision="" ;; esac

    echo ">>> Caching the released model from Hugging Face (about 1.7 GB)."
    echo "    repo     $hf_repo"
    echo "    revision ${hf_revision:-<unpinned — tracking the repo default branch>}"
    echo "    cache    ${HF_HOME:-$HOME/.cache/huggingface} (HF_HOME controls this)"
    if ! "$hf" download "$hf_repo" config.json model.safetensors \
        ${hf_revision:+--revision "$hf_revision"}; then
        weights_ok=false
        echo ">>> WARNING: the model download failed. The environment is still usable;" >&2
        echo "    re-run ./setup.sh to retry. If the repository is gated, authenticate first:" >&2
        echo "    .venv/bin/hf auth login" >&2
    fi
fi

# ── 8. Optional validation benchmarks ─────────────────────────────────────
# The wheel packages only the 'monomer' quickstart inputs; the rest are
# repository/Hub-only. Mirrors download_assets.sh's benchmark step.
if [[ "$with_benchmarks" == true ]]; then
    bench_repo="${RFD4_BENCHMARKS_REPO:-nvidia/RFD4-Proteina}"
    echo ">>> Downloading the validation benchmarks (~63 MB) into data/benchmarks/..."
    for benchmark in ae_pdb_temporal_holdout_2026_10_04 nanobody; do
        "$hf" download "$bench_repo" --repo-type dataset \
            ${RFD4_BENCHMARKS_REVISION:+--revision "$RFD4_BENCHMARKS_REVISION"} \
            --include "benchmarks/$benchmark/*" --local-dir "$project_root/data"
    done
fi

# ── 9. Upstream checkout (reference docs and the scripts/ the wheel omits) ─
# Nothing at runtime imports it: `python -m rfproteina.generate` always resolves
# to the wheel in .venv. deps/ is gitignored; a checkout anywhere else is not.
rfd4_repo_url="${RFD4_REPO_URL:-https://github.com/RosettaCommons/RFD4-Proteina.git}"
repo_dir="${RFD4_REPO_DIR:-$project_root/deps/RFD4-Proteina}"
if [[ "$with_repo" == true ]]; then
    if [[ -d "$repo_dir/.git" ]]; then
        echo ">>> Upstream checkout present at $repo_dir — leaving it untouched."
        echo "    Update it yourself with: git -C ${repo_dir#"$project_root"/} pull"
    elif [[ -d "$project_root/RFD4-Proteina/.git" ]]; then
        repo_dir="$project_root/RFD4-Proteina"
        echo ">>> Using the existing checkout at RFD4-Proteina/."
        echo "    NOTE: that path is NOT gitignored (deps/ is), so it would be"
        echo "    committed. To move it: mv RFD4-Proteina deps/RFD4-Proteina"
    else
        echo ">>> Cloning RFD4-Proteina into ${repo_dir#"$project_root"/}..."
        mkdir -p "$(dirname "$repo_dir")"
        git clone --depth 1 "$rfd4_repo_url" "$repo_dir"
        repo_cloned=true
    fi
fi

# ── 10. OpenFold3 refolding oracle (optional, ~5 GB) ──────────────────────
# Free and Apache-licensed, and the AF3-compatible alternative to AlphaFold3's
# gated weights: the oracle picks the OF3 branches off the provenance file that
# ships beside them. Mirrors download_assets.sh's OF3 step, sourcing the same
# artifact definitions so the pinned revision and checksums live in one place.
if [[ "$with_of3" == true ]]; then
    artifacts="$repo_dir/scripts/oracle_artifacts.sh"
    if [[ ! -r "$artifacts" ]]; then
        echo ">>> ERROR: $artifacts is missing; the upstream checkout is incomplete." >&2
        exit 1
    fi
    if ! command -v apptainer &>/dev/null; then
        echo ">>> ERROR: apptainer is not installed, so the oracle image cannot run." >&2
        echo "    sudo add-apt-repository -y ppa:apptainer/ppa" >&2
        echo "    sudo apt update && sudo apt install -y apptainer" >&2
        exit 1
    fi

    PATH="$project_root/.venv/bin:$PATH"  # download_oracle_runtime calls bare `hf`
    # shellcheck source=/dev/null
    source "$artifacts"
    cuda_major="${OF3_CUDA_MAJOR:-$(detect_oracle_cuda)}"

    echo ">>> Downloading OpenFold3 for CUDA $cuda_major (~5 GB) into ${data_dir#"$project_root"/}/..."
    select_of3_runtime "$cuda_major"
    download_oracle_runtime "$OF3_RUNTIME_FILE" "$OF3_RUNTIME_SHA256" "$data_dir"
    "$hf" download "$ORACLE_ARTIFACT_REPO" "${OF3_WEIGHTS_FILES[@]}" \
        --revision "$ORACLE_ARTIFACT_REVISION" --local-dir "$data_dir"
    mkdir -p "$data_dir/openfold3/jax_cache"

    af3_image="$data_dir/$OF3_RUNTIME_FILE"
    af3_model_dir="$data_dir/openfold3/weights"
    af3_jax_cache="$data_dir/openfold3/jax_cache"
    if [[ -w .env.local ]] && ! grep -q '^AF3_IMAGE=' .env.local; then
        {   echo
            echo "# OpenFold3 refolding oracle (added by setup.sh --with-of3)."
            echo "AF3_IMAGE=$af3_image"
            echo "AF3_MODEL_DIR=$af3_model_dir"
            echo "AF3_JAX_CACHE_DIR=$af3_jax_cache"
        } >> .env.local
        echo ">>> Recorded the oracle paths in .env.local."
    else
        echo ">>> .env.local already sets AF3_IMAGE (or is not writable); set these yourself:"
        echo "    AF3_IMAGE=$af3_image"
        echo "    AF3_MODEL_DIR=$af3_model_dir"
        echo "    AF3_JAX_CACHE_DIR=$af3_jax_cache"
    fi
    echo ">>> Select it per run with the Hydra override: metrics/refolding_oracles=of3"
fi

# ── 10b. Drop the checkout again ──────────────────────────────────────────
# --with-of3 needs it only for scripts/oracle_artifacts.sh, so a clone made on
# its behalf is temporary. One this script did not create is never touched.
if [[ "$repo_cloned" == true && "$keep_repo" == false ]]; then
    echo ">>> Removing the temporary checkout at ${repo_dir#"$project_root"/} (--keep-repo retains it)."
    rm -rf "$repo_dir"
    rmdir "$(dirname "$repo_dir")" 2>/dev/null || true
fi

# ── 11. Verify ────────────────────────────────────────────────────────────
echo ">>> Verifying the install..."
"$venv_python" - <<'PY'
from pathlib import Path
import rfd4_proteina as rfd4
import rfproteina
import torch

pkg = Path(rfproteina.__file__).parent
print(f"  rfd4-proteina {rfd4.__version__}")
print(f"  torch         {torch.__version__}")
print(f"  cuda          {torch.cuda.is_available()}", end="")
print(f" ({torch.cuda.get_device_name(0)})" if torch.cuda.is_available() else "")
print(f"  configs       {pkg / 'configs' / 'inference.yaml'}")
assert (pkg / "configs" / "inference.yaml").exists(), "packaged Hydra configs missing"
assert (pkg / ".project-root").exists(), "packaged .project-root marker missing"
PY

if [[ "$weights_ok" == false ]]; then
    echo
    echo "Environment ready, but the model weights are NOT cached — re-run ./setup.sh."
    exit 1
fi

cat <<EOF

Done. Next:

  Open workflow/rfd4/rfd4.ipynb and select the kernel
    "$KERNEL_DISPLAY"

  Or use the CLI from this directory (it reads .env.local from the cwd):
    .venv/bin/rfd4-generate --help
EOF
