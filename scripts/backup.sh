#!/usr/bin/env bash
# Backup del database: dump di Postgres caricato su un server FTP/FTPS/SFTP, con retention.
# Gira ogni notte da GitHub Actions (.github/workflows/backup.yml), ma si può lanciare anche a mano.
#
# Variabili richieste:
#   DATABASE_URL       stringa di connessione Postgres (Neon)
#   FTP_URL            destinazione, con la cartella: ftp://host/cartella  oppure  sftp://host/cartella
#   FTP_USER           utente FTP
#   FTP_PASSWORD       password FTP
# Variabili facoltative:
#   FTP_TLS            per ftp://: "true" (predefinito) usa FTP cifrato (FTPS esplicito), "false" FTP in chiaro
#   RETENTION_DAYS     giorni di backup da tenere sul server (predefinito 90)
#   BACKUP_PASSPHRASE  se impostata, il dump viene cifrato con gpg (AES256) prima del caricamento
#   PG_BIN             cartella di pg_dump/pg_restore (predefinito: quelli nel PATH)
set -euo pipefail

: "${DATABASE_URL:?manca DATABASE_URL}" "${FTP_URL:?manca FTP_URL}" "${FTP_USER:?manca FTP_USER}" "${FTP_PASSWORD:?manca FTP_PASSWORD}"
RETENTION_DAYS="${RETENTION_DAYS:-90}"
FTP_TLS="${FTP_TLS:-true}"
PG_DUMP="${PG_BIN:+$PG_BIN/}pg_dump"
PG_RESTORE="${PG_BIN:+$PG_BIN/}pg_restore"
PREFISSO="magazzino"

# data di oggi e data limite della retention, sia con date GNU (Linux) sia BSD (macOS)
OGGI="$(date -u +%F)"
LIMITE="$(date -u -d "-$RETENTION_DAYS days" +%F 2>/dev/null || date -u -v-"$RETENTION_DAYS"d +%F)"

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
FILE="$PREFISSO-$OGGI.dump"

echo "== Dump del database"
"$PG_DUMP" --format=custom --no-owner --no-acl --file="$DIR/$FILE" "$DATABASE_URL"
# controllo che il dump sia leggibile e contenga le tabelle dell'app
"$PG_RESTORE" --list "$DIR/$FILE" > "$DIR/indice.txt"
for t in materiali magazzino movimenti impostazioni; do
  grep -q "TABLE DATA public $t " "$DIR/indice.txt" || { echo "Il dump non contiene la tabella $t"; exit 1; }
done
echo "   $FILE: $(du -h "$DIR/$FILE" | cut -f1)"

if [[ -n "${BACKUP_PASSPHRASE:-}" ]]; then
  echo "== Cifratura"
  gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 --symmetric --cipher-algo AES256 \
      --output "$DIR/$FILE.gpg" "$DIR/$FILE" <<< "$BACKUP_PASSPHRASE"
  rm "$DIR/$FILE"
  FILE="$FILE.gpg"
fi

echo "== Caricamento"
# la password passa da variabile d'ambiente, non dalla riga di comando
export LFTP_PASSWORD="$FTP_PASSWORD"
lftp_cmd() {
  lftp -c "
    set cmd:fail-exit true;
    set net:max-retries 3; set net:timeout 30; set net:reconnect-interval-base 5;
    set ftp:ssl-force $FTP_TLS; set ftp:ssl-protect-data $FTP_TLS; set ssl:verify-certificate yes;
    set sftp:auto-confirm yes;
    open --env-password -u '$FTP_USER' '$FTP_URL';
    $1"
}
# prima con un nome provvisorio, poi rinominato: un caricamento interrotto non lascia un backup "valido" a metà
lftp_cmd "put $DIR/$FILE -o $FILE.parziale; mv $FILE.parziale $FILE;"
echo "   caricato $FILE"

echo "== Retention: elimino i backup più vecchi del $LIMITE ($RETENTION_DAYS giorni)"
ELENCO="$(lftp_cmd "cls -1 --sort=name;" || true)"
DA_CANCELLARE=()
while IFS= read -r nome; do
  nome="${nome##*/}"
  # solo i file creati da questo script: magazzino-AAAA-MM-GG.dump oppure .dump.gpg
  if [[ "$nome" =~ ^$PREFISSO-([0-9]{4}-[0-9]{2}-[0-9]{2})\.dump(\.gpg)?$ ]] && [[ "${BASH_REMATCH[1]}" < "$LIMITE" ]]; then
    DA_CANCELLARE+=("$nome")
  fi
done <<< "$ELENCO"
TOTALE=$(grep -cE "^(.*/)?$PREFISSO-[0-9]{4}-[0-9]{2}-[0-9]{2}\.dump(\.gpg)?$" <<< "$ELENCO" || true)
if (( ${#DA_CANCELLARE[@]} > 0 )); then
  CMD=""
  for f in "${DA_CANCELLARE[@]}"; do CMD+="rm $f; "; done
  lftp_cmd "$CMD"
  printf '   eliminato %s\n' "${DA_CANCELLARE[@]}"
fi
echo "   backup sul server: $(( TOTALE - ${#DA_CANCELLARE[@]} ))"
echo "== Fatto"
