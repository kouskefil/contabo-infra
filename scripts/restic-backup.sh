#!/usr/bin/env bash
#
# Sauvegarde hors site chiffree vers Backblaze B2, via restic.
#
# Ce script ne cree PAS les dumps PostgreSQL : il envoie le dernier dossier
# produit par stacks/postgres/scripts/backup.sh, ainsi que les secrets du
# serveur (qui ne sont nulle part ailleurs).
#
# Lance par systemd (restic-backup.timer) a 03:15, soit 45 minutes apres
# la sauvegarde PostgreSQL.
#
# Configuration attendue sur le serveur, hors Git :
#   /srv/restic/restic.env   (chmod 600) : depot et cles B2
#   /srv/restic/password     (chmod 600) : mot de passe du depot restic

set -euo pipefail

CONF=/srv/restic/restic.env
PASSWORD_FILE=/srv/restic/password
SOURCE_DUMPS=/srv/backups/postgres
METRICS_FILE=/srv/metrics/restic_backup.prom

DEBUT=$(date +%s)

# --- Metriques pour Prometheus (collecteur textfile de node-exporter) -------
#
# Ecriture atomique : fichier temporaire puis mv, pour que node-exporter ne
# lise jamais un fichier a moitie ecrit.
ecrire_metriques() {
  local succes="$1" snapshots="${2:-0}" taille="${3:-0}"
  local maintenant duree tmp
  maintenant=$(date +%s)
  duree=$(( maintenant - DEBUT ))
  tmp=$(mktemp "${METRICS_FILE}.XXXXXX")
  {
    echo "# HELP restic_backup_last_run_success 1 si la derniere sauvegarde hors site a reussi, 0 sinon."
    echo "# TYPE restic_backup_last_run_success gauge"
    echo "restic_backup_last_run_success ${succes}"
    echo "# HELP restic_backup_last_run_timestamp_seconds Date de fin de la derniere tentative."
    echo "# TYPE restic_backup_last_run_timestamp_seconds gauge"
    echo "restic_backup_last_run_timestamp_seconds ${maintenant}"
    echo "# HELP restic_backup_duration_seconds Duree de la derniere tentative."
    echo "# TYPE restic_backup_duration_seconds gauge"
    echo "restic_backup_duration_seconds ${duree}"
    echo "# HELP restic_backup_snapshots Nombre de snapshots presents dans le depot."
    echo "# TYPE restic_backup_snapshots gauge"
    echo "restic_backup_snapshots ${snapshots}"
    echo "# HELP restic_backup_repo_size_bytes Taille des donnees dedupliquees dans le depot."
    echo "# TYPE restic_backup_repo_size_bytes gauge"
    echo "restic_backup_repo_size_bytes ${taille}"
  } > "$tmp"
  chmod 644 "$tmp"
  mv "$tmp" "$METRICS_FILE"
}

# Echec par defaut : si le script meurt, est tue ou plante en chemin, la
# metrique dit "echec". Le trap n'est retire qu'a la toute derniere ligne.
trap 'ecrire_metriques 0' EXIT

# --- Verifications prealables ----------------------------------------------
[[ -r "$CONF" ]]          || { echo "Configuration illisible : $CONF" >&2; exit 1; }
[[ -r "$PASSWORD_FILE" ]] || { echo "Mot de passe illisible : $PASSWORD_FILE" >&2; exit 1; }
command -v restic >/dev/null || { echo "restic n'est pas installe" >&2; exit 1; }
command -v jq >/dev/null     || { echo "jq n'est pas installe" >&2; exit 1; }

# shellcheck disable=SC1090
source "$CONF"
export RESTIC_PASSWORD_FILE="$PASSWORD_FILE"
: "${RESTIC_REPOSITORY:?RESTIC_REPOSITORY absent de $CONF}"

# --- Ce qu'on sauvegarde ----------------------------------------------------
# 1. le dernier dossier de dumps PostgreSQL
DERNIER_DUMP=$(find "$SOURCE_DUMPS" -maxdepth 1 -type d -name '20*' | sort | tail -1)
[[ -n "$DERNIER_DUMP" ]] || { echo "Aucun dossier de sauvegarde dans $SOURCE_DUMPS" >&2; exit 1; }

# 2. les secrets des stacks (.env et dossiers secrets/)
#    -L suit le lien /srv/stacks -> /srv/infra/stacks
mapfile -t SECRETS < <(find -L /srv/stacks -maxdepth 2 \( -name '.env' -o -name 'secrets' \) 2>/dev/null)

# 3. la configuration de restic elle-meme, pour pouvoir la retrouver
#    (le mot de passe du depot n'y est PAS : il est hors du serveur)
SOURCES=("$DERNIER_DUMP" "${SECRETS[@]}" "$CONF")

echo "Sauvegarde hors site : $DERNIER_DUMP + ${#SECRETS[@]} fichier(s) de secrets"

# --- Envoi ------------------------------------------------------------------
restic backup --host contabo-vps --tag auto "${SOURCES[@]}"

# --- Retention --------------------------------------------------------------
# 7 jours, 4 semaines, 6 mois. --prune libere reellement l'espace distant.
restic forget --host contabo-vps --tag auto \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 6 \
  --prune

# --- Verification d'integrite ----------------------------------------------
# Structure a chaque execution, plus 10 % des donnees reellement relues.
# Le telechargement reste tres inferieur au quota gratuit de B2.
restic check --read-data-subset=10%

# --- Mesures ----------------------------------------------------------------
SNAPSHOTS=$(restic snapshots --json | jq 'length')
TAILLE=$(restic stats --mode raw-data --json | jq '.total_size')

echo "OK : ${SNAPSHOTS} snapshot(s), ${TAILLE} octets dedupliques dans le depot"

trap - EXIT
ecrire_metriques 1 "$SNAPSHOTS" "$TAILLE"
