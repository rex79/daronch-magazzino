# Deploy su Render + Neon (piani gratuiti)

Database Postgres su **Neon**, app su **Render** (Docker). Koyeb non è più utilizzabile gratuitamente per i nuovi account.

Chi fa cosa: **[Tu]** passaggi con account, password e token; **[Io]** passaggi che posso eseguire dopo il tuo ok.

## 0. Prima di iniziare
- [ ] Le PR "Passaggio da SQLite a PostgreSQL" e "Deploy" sono mergiate su `main`.
- [ ] **[Tu]** Scegli una password per l'area admin e conservala nel tuo gestore password.
- [ ] **[Tu]** Crea l'account su [Neon](https://neon.com) e su [Render](https://render.com) (con GitHub, senza carta se non la chiedono: se compare una richiesta di carta, fermati e ricontrolla il piano scelto).

## 1. Database su Neon
- [ ] **[Tu]** Crea un progetto, regione **Francoforte** (`eu-central-1`), per avere poca latenza con Render.
- [ ] Copia la stringa di connessione (dal pulsante "Connect"). Deve essere del tipo `postgresql://utente:password@host/db?sslmode=require`.
- [ ] Se l'app non riesce a connettersi e la stringa contiene `channel_binding=require`, rimuovi quel parametro.
- Nota: il database va in pausa dopo 5 minuti senza richieste e riparte da solo; il piano gratuito ha 100 ore di calcolo al mese e 1 GB di spazio, più che sufficienti per questo uso. Condizioni da ricontrollare sul sito, cambiano spesso.

## 2. App su Render
- [ ] **[Tu]** New + > **Blueprint** e scegli il repo `rex79/daronch-magazzino`: Render legge `render.yaml` (servizio web Docker, piano **Free**, Francoforte).
- [ ] **[Tu]** Quando lo chiede, inserisci come segreti:
  - `DATABASE_URL` = stringa di connessione di Neon
  - `ADMIN_PASSWORD` = la password scelta
- [ ] Controlla che il piano mostrato sia **Free** prima di confermare.
- [ ] Attendi il deploy: lo stato diventa "Live" e le tabelle si creano da sole al primo avvio.
- Nota: il servizio gratuito si addormenta dopo 15 minuti senza richieste e la prima richiesta successiva impiega circa un minuto. Ha un tetto di 750 ore al mese: per un solo servizio basta.

## 3. Verifiche dopo il deploy
- [ ] Apri l'URL pubblico (`https://magazzino-xxxx.onrender.com`): compare la lista dei materiali (vuota prima dell'import).
- [ ] `/#/admin` chiede la password e la accetta.
- [ ] In Admin crea un articolo di prova, registra un carico, poi eliminalo.

## 4. Passaggio da Heroku (giorno del go-live)
Da fare sul tuo Mac. Serve `DATABASE_URL` di Neon nel file `.env`, la CLI `heroku` autenticata e `psql`.

- [ ] Nei giorni prima: prova il passaggio senza salvare niente (esporta da Heroku, carica su Neon dentro una transazione e annulla):
  ```bash
  scripts/go-live.sh
  ```
  Deve finire con "Prova riuscita" e le barre totali uguali tra nuova app e Heroku.
- [ ] Avvisa gli operatori e ferma la vecchia app, così nessuno registra movimenti durante il passaggio:
  ```bash
  heroku maintenance:on -a daronch-magazzino
  ```
- [ ] Passaggio vero (rifiuta di partire se Heroku non è in manutenzione o se sulla nuova app ci sono già movimenti):
  ```bash
  scripts/go-live.sh --esegui
  ```
- [ ] Verifica a campione 5 articoli (barre e kg) tra vecchia e nuova app.
- [ ] Sul tablet apri `https://magazzino-urxs.onrender.com` e aggiungilo alla schermata Home.
- [ ] Scarica un export CSV da Admin e conservalo come backup iniziale.
- [ ] Lascia Heroku in manutenzione e spegnilo solo dopo qualche giorno di uso senza problemi.

## 5. Dopo il lancio
- [ ] Configura il backup giornaliero su FTP (sezione 6). L'export CSV da Admin resta utile per una copia leggibile in Excel.
- [ ] Controlla ogni tanto il consumo di ore di calcolo su Neon.

## 6. Backup giornaliero su FTP
Ogni notte (02:15 UTC) GitHub Actions esegue `.github/workflows/backup.yml`: fa il dump del database con `pg_dump`, lo carica sul server FTP come `magazzino-AAAA-MM-GG.dump` (o `.dump.gpg` se cifrato) e cancella i backup più vecchi di 90 giorni. Tocca solo i file con quel nome, il resto della cartella non viene mai modificato.

### Configurazione (una volta)
- [ ] **[Tu]** Crea sul server FTP la cartella dei backup (es. `backup-magazzino`). Meglio un utente FTP dedicato che veda solo quella cartella.
- [ ] **[Tu]** Su GitHub, in Settings > Secrets and variables > Actions > **Secrets**, aggiungi:
  - `BACKUP_DATABASE_URL`: stringa di connessione Neon (la stessa di `.env`)
  - `BACKUP_FTP_URL`: `ftp://host/backup-magazzino` oppure `sftp://host/backup-magazzino`
  - `BACKUP_FTP_USER` e `BACKUP_FTP_PASSWORD`
  - facoltativo `BACKUP_PASSPHRASE`: se c'è, i dump vengono cifrati. **Conservala nel gestore password**: senza, i backup non si aprono.

  Oppure da terminale, nella cartella del progetto (ogni comando chiede il valore):
  ```bash
  gh secret set BACKUP_DATABASE_URL
  gh secret set BACKUP_FTP_URL
  gh secret set BACKUP_FTP_USER
  gh secret set BACKUP_FTP_PASSWORD
  ```
- [ ] Se il server accetta solo FTP non cifrato, aggiungi in **Variables** `BACKUP_FTP_TLS` = `false` (di default il collegamento FTP è cifrato, FTPS). `BACKUP_RETENTION_DAYS` cambia i 90 giorni.
- [ ] Prova subito: Actions > Backup database > **Run workflow**, poi controlla che il file sia sul server.

### Da sapere
- Se un backup fallisce, GitHub manda una email a chi ha modificato per ultimo il workflow.
- Su un repository pubblico GitHub sospende i workflow pianificati dopo 60 giorni senza commit: avvisa per email prima, e basta riattivarlo da Actions con un clic.
- I log del workflow sono pubblici come il repository, ma non contengono né i dati né le password (GitHub li maschera).

### Ripristino
```bash
gpg -d magazzino-AAAA-MM-GG.dump.gpg > magazzino.dump    # solo se cifrato
pg_restore --clean --if-exists --no-owner --no-acl -d '<stringa di connessione Neon>' magazzino.dump
```
Serve `pg_restore` di versione uguale o superiore a quella di Postgres su Neon (oggi 18; su Mac: `brew install libpq`).
