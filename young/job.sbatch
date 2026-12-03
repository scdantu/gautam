#!/bin/bash
# Project Gautam on MMM Hub Young (Slurm section, young-ng), one GPU.
# Submit from your gautam folder:
#   cd <gautam folder>
#   GAUTAM_STEP=graph-dry sbatch young/job.sbatch       (step: check|full|abstracts|graph-dry|graph|eval|all)
#SBATCH --job-name=gautam
#SBATCH --nodes=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=16
#SBATCH --mem-per-cpu=8G
#SBATCH --gres=gpu:1,tmpfs:20G
#SBATCH --time=24:00:00
#SBATCH --output=gautam-young-%j.out
# If your project needs an account/budget or a GPU partition, add e.g.:
##SBATCH --account=<your budget>
##SBATCH --partition=<gpu partition from `sinfo`>
set -uo pipefail
export GAUTAM_HOME="${SLURM_SUBMIT_DIR:-$PWD}"
[ -f "$GAUTAM_HOME/young/setup.sh" ] || { echo "Submit from your gautam folder (cd there first)."; exit 1; }
export GAUTAM_CONFIG="$GAUTAM_HOME/young/gautam.young.toml"
export GAUTAM_VENV="$GAUTAM_HOME/.venv-young"
module purge 2>/dev/null || true
bash "$GAUTAM_HOME/hpc/pipeline.sh" "${GAUTAM_STEP:-all}"
