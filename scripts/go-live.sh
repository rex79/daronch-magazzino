#!/usr/bin/env bash
# Ricarica su Neon i dati aggiornati dalla vecchia app Heroku, il giorno del passaggio.
#
#   scripts/go-live.sh            prova: fa tutto dentro una transazione e poi la annulla (ROLLBACK)
#   scripts/go-live.sh --esegui   passaggio vero: salva i dati (COMMIT). Richiede Heroku in manutenzione.
#
# Serve: DATABASE_URL di Neon nel file .env (o nell'ambiente), la CLI heroku autenticata e psql.
# Opzionale: HEROKU_APP (predefinita: daronch-magazzino).
#
# Cosa fa, in una sola transazione su Neon:
#   1. si ferma se sulla nuova app ci sono già movimenti (non vanno persi)
#   2. sostituisce le tabelle vecchie magazzinos/materialis con quelle esportate ora da Heroku
#   3. svuota materiali/magazzino/movimenti e rilancia scripts/migra-heroku.sql
#   4. controlla che le barre totali coincidano con Heroku, altrimenti annulla tutto
set -euo pipefail

cd "$(dirname "$0")/.."
ESEGUI=false
[[ "${1:-}" == "--esegui" ]] && ESEGUI=true
APP="${HEROKU_APP:-daronch-magazzino}"

if [[ -z "${DATABASE_URL:-}" && -f .env ]]; then set -a; source .env; set +a; fi
[[ -n "${DATABASE_URL:-}" ]] || { echo "Manca DATABASE_URL (file .env)"; exit 1; }
command -v heroku >/dev/null || { echo "Manca la CLI heroku"; exit 1; }
command -v psql >/dev/null || { echo "Manca psql"; exit 1; }

if $ESEGUI; then
  if ! heroku maintenance -a "$APP" | grep -qi on; then
    echo "Heroku non è in manutenzione: prima lancia  heroku maintenance:on -a $APP"
    exit 1
  fi
fi

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
COL_MAG="id, materiale, forma, misura, peso, barre, quantita, created_at, updated_at, note, spessore"
COL_MAT="id, nome, created_at, updated_at, ordine, livello"

echo "== Esporto i dati da Heroku ($APP)"
heroku pg:psql -a "$APP" -c "\copy (SELECT $COL_MAG FROM magazzinos) TO '$DIR/magazzinos.csv' CSV" >/dev/null
heroku pg:psql -a "$APP" -c "\copy (SELECT $COL_MAT FROM materialis) TO '$DIR/materialis.csv' CSV" >/dev/null
RIGHE=$(wc -l < "$DIR/magazzinos.csv" | tr -d ' ')
BARRE=$(heroku pg:psql -a "$APP" -c "SELECT 'BARRE=' || coalesce(sum(barre), 0) FROM magazzinos" | grep -o 'BARRE=[0-9.]*' | cut -d= -f2)
[[ -n "$BARRE" && "$RIGHE" -gt 0 ]] || { echo "Export da Heroku vuoto o non riuscito"; exit 1; }
echo "   $RIGHE righe, $BARRE barre totali"

FINE=ROLLBACK
$ESEGUI && FINE=COMMIT
echo "== Carico su Neon ($([[ $FINE == COMMIT ]] && echo 'PASSAGGIO VERO' || echo 'prova, verrà annullata'))"
psql "$DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -v barre_heroku="$BARRE" <<SQL
BEGIN;
DO \$\$ BEGIN
  IF EXISTS (SELECT 1 FROM movimenti) THEN
    RAISE EXCEPTION 'Sulla nuova app ci sono già movimenti registrati: non sovrascrivo niente';
  END IF;
END \$\$;

TRUNCATE public.magazzinos, public.materialis;
\copy public.magazzinos ($COL_MAG) FROM '$DIR/magazzinos.csv' CSV
\copy public.materialis ($COL_MAT) FROM '$DIR/materialis.csv' CSV

TRUNCATE movimenti, magazzino, materiali RESTART IDENTITY CASCADE;
\i scripts/migra-heroku.sql

SELECT (SELECT count(*) FROM materiali) AS materiali, (SELECT count(*) FROM magazzino) AS articoli,
       (SELECT count(*) FROM magazzinos) AS righe_heroku, (SELECT sum(barre) FROM magazzino) AS barre_nuove,
       :'barre_heroku'::numeric AS barre_heroku
\gset
\echo '   materiali:' :materiali ' articoli:' :articoli '(righe Heroku:' :righe_heroku ')'
\echo '   barre nuova app:' :barre_nuove ' barre Heroku:' :barre_heroku
-- le variabili di psql non entrano nei blocchi DO: passo il valore da una tabella temporanea
CREATE TEMP TABLE riferimento_heroku ON COMMIT DROP AS SELECT :'barre_heroku'::numeric AS barre;
DO \$\$ BEGIN
  IF abs((SELECT sum(barre) FROM magazzino)::numeric - (SELECT barre FROM riferimento_heroku)) > 0.001 THEN
    RAISE EXCEPTION 'Le barre totali non coincidono con Heroku: annullo';
  END IF;
END \$\$;
$FINE;
SQL

if $ESEGUI; then
  echo "== Fatto: dati salvati su Neon. Controlla l'app e poi lascia Heroku in manutenzione."
else
  echo "== Prova riuscita, niente è stato salvato. Il giorno del passaggio: heroku maintenance:on -a $APP, poi scripts/go-live.sh --esegui"
fi
