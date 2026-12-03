#!/bin/bash
# Project Gautam on any Slurm GPU cluster: the steps, shared by every cluster's job script.
#   bash hpc/pipeline.sh STEP      (normally called from a job script, e.g. young/job.sbatch)
# STEP:
#   check      what this node can reach (GPU, NCBI, Crossref, Europe PMC)
#   full       read PDFs, Crossref, collect + download + ingest open-access full text, fingerprint, archive
#   abstracts  open-access reviews (full text) + abstracts for all records on your topics/authors, fingerprint
#   graph-dry  read reference lists, weigh missing papers, list the 50 heaviest (adds nothing)
#   graph      weighted citation-graph rounds (GRAPH_ROUNDS, default 3), fetch full text, fingerprint
#   eval       search-quality check on known-answer questions
#   all        full, abstracts, graph, eval in turn (resumable: re-run picks up where it stopped)
# Needs: GAUTAM_HOME (gautam folder), GAUTAM_CONFIG (settings file), GAUTAM_VENV (python environment).
set -uo pipefail
STEP="${1:-check}"
cd "${GAUTAM_HOME:?set GAUTAM_HOME to your gautam folder}" || exit 1
export HF_HOME="${HF_HOME:-$GAUTAM_HOME/.hf}" HF_HUB_OFFLINE=1 GAUTAM_NO_WAL=1
export GAUTAM_CONFIG="${GAUTAM_CONFIG:?set GAUTAM_CONFIG to the settings file}"
source "${GAUTAM_VENV:?set GAUTAM_VENV to the python environment}/bin/activate"
CORES="${SLURM_CPUS_PER_TASK:-$(nproc)}"

ok() { curl -s -o /dev/null -m 30 -w "%{http_code}" "$1" | grep -q "^2"; }
ok "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/einfo.fcgi" && NCBI=1 || NCBI=0
ok "https://api.crossref.org/works?rows=0" && CROSSREF=1 || CROSSREF=0
ok "https://www.ebi.ac.uk/europepmc/webservices/rest/search?query=protein&format=json&pageSize=1" && EPMC=1 || EPMC=0
python -c "import torch; print('GPU:', torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'none')"
echo "Reachable: NCBI=$NCBI Crossref=$CROSSREF EuropePMC=$EPMC | cores=$CORES | config=$GAUTAM_CONFIG"
need_gpu() { python -c "import torch,sys; sys.exit(0 if torch.cuda.is_available() else 1)" \
             || { echo "No GPU visible: run this step inside a GPU job"; exit 1; }; }
need_net() { [ "$EPMC" = 1 ] || { echo "Europe PMC not reachable from this node: $1 needs it"; exit 1; }; }
XREF=""; [ "$CROSSREF" = 1 ] || XREF="--no-crossref"
SRC=both; [ "$EPMC" = 1 ] || SRC=ncbi

full() {
  need_gpu
  echo "=== full: read PDFs ==="; gautam index --stage read --workers "$CORES"
  [ "$CROSSREF" = 1 ] && { echo "=== Crossref ==="; gautam index --stage meta; }
  [ "$EPMC" = 1 ] && { echo "=== collect open-access full text (topics + authors) ==="; gautam harvest collect; }
  if [ "$NCBI" = 1 ] || [ "$EPMC" = 1 ]; then
    echo "=== download full text ==="; gautam harvest download --to harvest_xml --source "$SRC"; fi
  [ -d harvest_xml ] && { echo "=== ingest ==="; gautam harvest ingest --from harvest_xml; }
  echo "=== fingerprint ==="; gautam index --stage embed
  gautam archive; gautam status
}
abstracts() {
  need_gpu; need_net abstracts
  echo "=== open-access reviews ==="
  gautam harvest count --reviews; gautam harvest collect --reviews
  gautam harvest download --to harvest_xml --source "$SRC"; gautam harvest ingest --from harvest_xml
  echo "=== abstracts, all years, topics + authors ==="
  gautam harvest count --scope all; gautam harvest abstracts
  echo "=== fingerprint ==="; gautam index --stage embed; gautam status
}
graph_refs() {
  local XML=""; [ -d harvest_xml ] && XML="--xml harvest_xml"
  echo "=== reference lists ==="; gautam graph refs $XML $XREF
  gautam graph coverage
}
graph_dry() { need_gpu; need_net graph; graph_refs; gautam graph score; gautam graph top -n 50; }
graph() {
  need_gpu; need_net graph; graph_refs
  echo "=== weighted rounds ==="; gautam graph round --rounds "${GRAPH_ROUNDS:-3}" $XREF
  gautam graph top -n 50
  echo "=== full text for added papers, fingerprint ==="
  gautam harvest download --to harvest_xml --source "$SRC"; gautam harvest ingest --from harvest_xml
  gautam graph refs --xml harvest_xml $XREF; gautam index --stage embed
  gautam graph coverage; gautam status
}
evaluate() { need_gpu; [ -f tests/eval_pduarticles.json ] && gautam eval; }

case "$STEP" in
  check) ;;
  full) full ;;
  abstracts) abstracts ;;
  graph-dry) graph_dry ;;
  graph) graph ;;
  eval) evaluate ;;
  all) full && abstracts && graph && evaluate ;;
  *) echo "unknown step '$STEP' (check|full|abstracts|graph-dry|graph|eval|all)"; exit 1 ;;
esac
