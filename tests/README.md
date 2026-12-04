# Harnais de test — satellite-deploy

Tout est validable **sans machine cible**. Ce dossier contient les stubs, les inventaires
de test et les scripts d'assertion.

## Lancer

Toutes les suites tournent **dans le conteneur AlmaLinux 9 / ansible-core 2.14**
(`Containerfile`), la version du seed. `make` construit l'image (cache) puis lance la suite
demandée dans un conteneur jetable où le dépôt est monté en `/repo`. Lancée directement sur
le poste, ou avec un autre ansible-core, une suite **refuse** de tourner
(`tests/lib/require_container.sh`, rc 3) : en `connection=local`, elle modifierait le poste.

```bash
make test                  # toutes les suites obligatoires (tests/run_all.sh, en conteneur)
make test-preflight        # une suite ; aussi : test-certificates, test-subscription,
                           # test-installer, test-post-checks, test-hpam, test-storage,
                           # test-site-vars, test-history, test-vars, test-blocking,
                           # test-run-wrapper
bash tests/run_in_container.sh tests/test_x.sh   # équivalent direct
make lint                  # yamllint + ansible-lint + syntax-check (sur le poste)
```

Exécuter les playbooks passe par `./run.sh` (fait `cd` à la racine avant Ansible) :
`./run.sh playbooks/preflight.yml -i inventory/qual.yml`. Voir `make preflight-qual|prod`.

## Ce que le harnais teste — et ce qu'il ne teste PAS

Sous `simulate`, seuls les contrôles ne dépendant ni d'une VM ni de l'AD s'exécutent.
Les autres sont **sautés**, pas testés : le harnais prouve alors seulement qu'ils sont
sautés. Le tableau dit explicitement ce qui est couvert.

### Rôle `preflight`

| Contrôle | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| `check_become` (élévation, en tête des 3 playbooks, avant la collecte des faits) | oui (stub `sudo-ok`) | oui (stub `sudo-password-required` : échec en tête des 3 vrais playbooks, message `-K`, aucune autre tâche) | Vrai sudo et vrai « Missing sudo password » (SSH) : sur la VM. `ansible_become_user=daemon` dans le test : en connexion locale, Ansible saute `become` si l'utilisateur courant est déjà la cible. |
| `check_cwd` (racine)    | oui (happy path) | non¹ | ¹ Le mauvais CWD casse avant le rôle (« rôle introuvable ») ; l'assertion couvre les cas où le rôle est trouvé mais le CWD faux. |
| `guard_simulate`        | oui (happy path) | oui (`simulate=true` sur `prod.yml`) | — |
| `check_hpam_tls` (TLS vérifié vers l'instance HPAM désignée et le service de clé d'API) | oui (faux HPAM, AC de test) | oui (AC non fournie → adresse de l'instance nommée ; service de clé injoignable → son adresse nommée) | Vraie AC interne, vrais serveurs P et Q : sur le seed. |
| `check_seed`            | non | non | Sauté sous `simulate`. Dépend du `hostname -f` réel du seed, non représentable hors infra. |
| `check_site_vars`       | oui | oui (alias, org, emplacement, URL HPAM, seed, code d'instance HPAM vides ; code hors P/Q ; variable HPAM à null, optionnelle ou non ; variable obligatoire à null ; dossier HPAM sans antislash, PFX et admin) | — |
| `check_system`          | oui | oui (RAM, CPU, swap, RHEL 8, aarch64, /var/log, cumul sur /, /tmp noexec, aucun montage, hostname court, majuscules, locale, compte SSSD) | Distribution RHEL (conteneur AlmaLinux) ; vrais faits de la VM ; **mémoire dynamique Hyper-V : non détectable, contrôle manuel**. |
| `check_time` (chrony) | oui (sortie réelle de `chronyc tracking`, stub) | oui (non synchronisé, décalage 2,5 s, chronyd injoignable) | Vrai chronyd : sur la VM. |
| `check_dns` (A + PTR + alias) | oui (résolution réelle : `--hostname`/`--add-host`) | oui (alias non résolu, alias ailleurs, PTR ≠ FQDN) | DNS de l'AD : sur la VM. |
| racine du PFX ancre active de la cible | oui | oui (racine retirée du magasin) | — |
| `check_certificate` (PFX) | oui (moderne ; ancien format signalé) | oui (FQDN absent, alias absent, sans racine, clé non appariée, non PKCS#12, mauvais mot de passe, secret introuvable, alias = FQDN, alias vide, PFX 0644, répertoire 0755, autre propriétaire, PFX absent) | Vrai PFX de la PKI et vrai HPAM : sur le seed. |
| `check_pristine`        | oui (absence ; `satellite-answers.yaml` seul accepté) | oui (`.installed` ; `last_scenario.yaml` lien pendant) | Les marqueurs viennent du code amont : à confirmer sur la VM. |
| `check_mounts`          | oui (faits injectés : pulp et pgsql dédiés XFS) | oui (pulp absent, pgsql absent, les deux absents — un message par volume —, ext4, sous le minimum, même périphérique que /) | Vrais volumes XFS/LVM : sur la VM. Auparavant sauté sous `simulate` : c'est pourquoi le plantage de `success_msg` sur volume absent (templaté avant `that` en 2.14) n'a été vu que sur la VM de qualification. |
| `check_selinux_crypto`  | non | non | Sauté sous `simulate`. SELinux non exposé dans un conteneur comme sur une VM. |
| `check_placeholders` (vars + secrets vault) | oui | oui (`<<...>>` sur une var ET sur un secret vault) | — |
| `check_disk_throughput` | oui (stub `dd`, sorties réelles : GB/s, MB/s, kB/s, « 1 byte » + durée en notation scientifique ; débit calculé octets/durée ; avertissement sous 80 Mo/s sans échec ; arguments `oflag=direct conv=fdatasync` vérifiés) | oui (sortie illisible → échec explicite, jamais « 0 Mo/s » ; dd en échec → cause affichée) | Vrai disque : sur la VM. Avant : seul « MB/s » était lu, d'où « 0 Mo/s » pour 4,6 GB/s sur la VM de qualification. |

### `run.sh` (`tests/test_run_wrapper.sh`, faux `ansible-playbook` qui journalise)

| Cas | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| options transmises telles quelles (`-K`, `--check`, `-e` à espaces, `-vv`) | oui | — | — |
| lancement depuis la racine, appel depuis un autre répertoire | oui | — | — |
| refus avant `ansible-playbook` : sans `-i`, inventaire sans hôte (modifié à la main), inventaire inexistant, `--limit` sans correspondance | — | oui | — |
| formes `--inventory=`, `-i` collé, `-l` collé | oui | — | — |
| vault chiffré sans mot de passe : comptage des hôtes sans déchiffrement | oui | — | — |
| avertissement « NE PAS MODIFIER » en tête de `inventory/{prod,qual}.yml` | oui | — | — |

### Rôle `certificates` (PFX factices de `tests/gen_test_certs.sh`, faux HPAM)

| Tâche | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| extraction sur la cible : clé PKCS#8 non chiffrée, certificat, chaîne intermédiaire + racine | oui | — | — |
| fichiers 0600 root, répertoire 0700 ; droits dégradés et propriétaire étranger corrigés | oui | — | — |
| contrôle bloquant de l'état final (`verify_perms.yml`) | oui | oui (clé appartenant à `nobody` → échec, cause nommée) | — |
| garde statique : aucun `owner`/`group` paramétrable dans le rôle | oui | — | — |
| idempotence (second passage `changed=0`) | oui | — | — |
| PFX à l'ancien format (`-legacy`) extrait et signalé | oui | — | `-legacy` sur la vraie cible RHEL 9 : à vérifier sur la VM. |
| mauvais mot de passe ; clé non appariée (rien n'est écrit) | — | oui | — |
| aucun mot de passe ni clé privée en sortie `-vvv` | oui | — | — |

### Rôle `subscription`

| Tâche | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| `register` (ligne construite) | oui (`--org`/`--activationkey` via stub) | oui (cible non enregistrée sans clé → refus, aucun register) | **Register RÉEL non couvert** : nécessite le réseau CDN Red Hat. |
| idempotence (cible déjà enregistrée, 4 repos actifs) | oui (`changed=0`, ni register ni repos) | — | — |
| activation des 4 repos | oui (4 repos exacts, ni plus ni moins) | — | — |
| `subscription-manager status` (bloquant) | oui (rc=0) | oui (stub rc=1 → arrêt) | — |
| `dnf update` (`*` latest) | non | — | **Non couvert** : mise à jour réelle, gardée par `manage_os_updates` (false sur le conteneur sans repos, verrouillé hors harnais). |
| reboot conditionnel | non | — | **Non couvert** : `needs-restarting` + `reboot`, gardés par `manage_os_updates`. |

### Rôle `hpam_read` (faux serveur HPAM HTTPS, `tests/fixtures/fake_hpam.py`)

| Cas | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| réponse en liste / en objet seul | oui | — | — |
| secret, clé d'API, cookie absents de la sortie `-vvv` | oui | — | — |
| déconnexion (succès et échec) | oui | — | — |
| dossier avec antislash encodé (piège d'échappement 2.14) | oui | — | — |
| titre exact : ambigu (2), préfixe seul (0), inconnu (0) ; à 0 résultat, pistes affichées (préfixe de domaine du dossier, signalé si aucun antislash ; titre incomplet ; coffre inaccessible) | — | oui | — |
| mot de passe vide | — | oui | — |
| vérification TLS active (AC non fournie → refus, cause affichée) | — | oui | — |
| paramètres manquants (titre, code d'instance) | — | oui | — |
| 401 à l'ouverture de session après clé d'API obtenue → piste `hpam_environment_code` | — | oui | — |
| variables à null : `hpam_run_as_password`, `hpam_ca_path` traitées comme vides ; obligatoire (`hpam_run_as_domain`) → échec qui la nomme | oui | oui | — |
| Kerberos réel (`use_gssapi`), vraie API BeyondTrust | non | — | **Non couvert** : le faux serveur ne demande pas `Negotiate`. Noms de champs (`Title`, `Id`, `Password`) repris de rhel_post_install, à confirmer contre le vrai HPAM. |

### Rôle `storage` / `playbooks/storage.yml` (disque fictif, stubs)

| Cas | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| simulation : plan, taille en octets, aucune écriture | oui | — | — |
| exécution confirmée : ordre et arguments exacts, fstab par UUID, relecture finale | oui | — | **Vraies commandes non exercées** : pas de `/dev/loop-control` dans le conteneur sans root (même `--privileged`). Sortie réelle de `lsblk`/`wipefs` à confirmer sur la VM. |
| idempotence (layout déjà conforme) | oui | — | — |
| confirmation erronée ; confirmation dans un fichier (host_vars) | — | oui | Un `-e @fichier` hors dépôt n'est pas détectable. |
| refus : partitions, monté, autre PV, signature wipefs, trop petit, VG existant, paquet installé, données présentes, fstab existant, introuvable, pulp sous le minimum, périphérique invalide/vide | — | oui (aucune écriture, même confirmé) | — |

### Rôle `satellite_installer`

| Tâche | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| paquet `satellite` | non | oui (verrou `satellite_package_install=false` refusé sur qual) | Installation réelle : repos Satellite du CDN absents du conteneur. |
| `katello-certs-check` après le paquet (bloquant) | oui (`-c/-k/-b`) | oui (stub rc=1 → installer jamais appelé) | — |
| ligne construite | oui (`--scenario`, org/emplacement cités en un seul argument, 9 options + tuning, discovery) | oui (DHCP/DNS/Puppet activés absents ; discovery absente si variable à false) | « prod ET qual » ne fait varier que `env_name` dans le double de test : la ligne ne dépend d'aucune variable propre à l'environnement hormis org/emplacement. |
| `--noop` systématique avant le run | oui (dry-run journalisé) | — | — |
| idempotence (garde sur answers) | oui (answers présent → non relancé) | — | — |
| échec bloquant | — | oui (stub rc=1 → arrêt) | — |
| mot de passe admin : jetable (40 car.) à l'installer, réel (HPAM) posé par `PUT /api/users/:id`, vérifié par connexion | oui (faux Foreman HTTPS) | oui (mot de passe admin inconnu → aucun PUT, message) | Vraie API 6.19 : `current_password` à confirmer sur la VM. |
| aucun mot de passe (réel ni jetable) en sortie `-vvv` | oui | — | — |
| `satellite-answers.yaml` en 0600 root (bloquant) | oui | oui (0644, absent) | — |
| installation RÉELLE | non | — | **Non couvert** : le vrai satellite-installer exige le paquet `satellite`, absent du conteneur (repos Satellite du CDN uniquement). Seule la ligne construite est vérifiable hors ligne. |

### Rôle `post_checks`

| Tâche | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| `satellite-maintain health check` (bloquant) | oui (rc=0) | oui (stub rc=1 → arrêt) | — |
| `satellite-maintain service status` (bloquant) | oui (rc=0) | oui (stub rc=1 → arrêt) | — |
| `/api/status` sain (pas juste 200) | non | — | **Non couvert** : exige un Satellite répondant en HTTPS. Sauté sous `simulate`. |
| ports en écoute (443/8000/8883 tcp, 69 udp) | non | — | **Non couvert** : exige les services réels à l'écoute. Sauté sous `simulate`. **MQTT 8883 probablement faux** (doc et code amont : 1883) — à trancher sur la VM. |

### Rôle `os_prep`

| Tâche | Testé positif | Testé négatif | Non couvert — pourquoi |
|---|:---:|:---:|---|
| paquets de base (`dnf`) | non | — | **`os_prep_base_packages` vidé sur le conteneur** : liste vidée dans le double de test ; la liste réelle est vérifiée sur la VM (FIRST-DEPLOY). |
| `hostname` (FQDN) | non | — | **Nécessite systemd.** Non exerçable dans le conteneur non privilégié (CI cible inconnue → on ne parie pas sur `--privileged`). |

### Playbook complet `deploy_satellite.yml`

| Comportement | Testé | Comment |
|---|:---:|---|
| `preflight` (pre_tasks) bloque les rôles | oui | `test-blocking` : preflight forcé en échec → **aucun** rôle ne tourne (rôle marqueur inoffensif à la place des vrais, aucun risque de muter le poste). Contrôle positif inclus. |
| déploiement bout-en-bout | non | Voir « Intégration conteneur » ci-dessous : non faisable sur conteneur nu. |

Les lignes « non couvert » ne seront exerçables que contre une vraie VM (SELinux + XFS +
systemd) ou en payant le coût d'un conteneur privilégié. Elles sont documentées ici pour
qu'on sache précisément ce qu'on ne teste pas — 80 % couverts avec un tableau lucide valent
mieux que 95 % au prix d'un conteneur que personne ne lance en CI.

## Intégrité du harnais : une suite absente = ROUGE

`make test` passe par `tests/run_all.sh`, qui porte la **liste explicite des suites
obligatoires**. Si une suite disparaît du disque, perd son `+x`, ou manque à l'appel du
compte, la cible **échoue** — jamais un vert amputé. Motivation : à un tour, le Makefile
tronqué a laissé `make test` vert alors qu'une suite ne tournait pas. Un harnais qui se ment
inspire une confiance pire qu'une absence de harnais. Prouvé : retirer un fichier ou son `+x`
produit un ROUGE.

## Gates : placeholders et secrets

**Placeholders** — il n'y a **pas** de `test_placeholders.sh` séparé, et c'est délibéré : le
dépôt committé contient légitimement des `<<...>>` (valeurs de site non remplies). Le seul
gate pertinent est `preflight/check_placeholders`, exécuté au déploiement contre les variables
**résolues** (inventaire + vault), y compris les **secrets du vault** et les serveurs NTP. Un
second mécanisme statique ne ferait que diverger.

**`test_no_secrets.sh`** — scan best-effort des fichiers de config réels.

| Ce qu'il prouve | Ce qu'il NE prouve PAS |
|---|---|
| Pas de bloc de clé privée PEM, pas de `password`/`key`/`token` en clair dans inventory/, roles/, playbooks/, racine | Rien sur l'historique Git ; rien sur un fichier hors scope |

**`test_history_clean.sh`** — aucune valeur réelle du site dans l'arbre suivi **ni dans tout
l'historique** (`git log -p --all` : contenus, messages, branches, tags). Les motifs sont lus
dans `tests/forbidden_patterns.local`, **ignoré par git** (publier la liste publierait les
valeurs) ; un motif par ligne, chaîne fixe, insensible à la casse. Le test n'affiche que des
noms de fichiers et des identifiants de commits, jamais une valeur. Auto-contrôle : il doit
retrouver un motif connu, sinon il échoue. **Sans le fichier, il affiche un AVERTISSEMENT et
n'a rien contrôlé** (clone neuf, CI) : ce vert-là ne prouve rien.

La vraie protection reste le `.gitignore` (`vault.yml`, `tests/certs/`) + la discipline du
vault. `tests/` est exclu du scan (fausses valeurs par conception). Ce test attrape le secret
collé par accident, pas l'attaquant — la ligne verte ne doit pas endormir la vigilance.

## Conteneur de test : ce qu'il permet, ce qu'il ne permet pas

Le conteneur AlmaLinux 9 est à la fois l'**environnement d'exécution** (ansible-core 2.14,
Python 3.9, comme le seed) et la **cible simulée** (`connection=local`). Les rôles qui
modifient le système le font donc dans un conteneur jetable.

Il est **non privilégié et sans systemd** : `os_prep` (`hostname`) n'y est
pas exerçable, et le déploiement bout-en-bout reste réservé à une vraie VM.

Le garde-fou le plus critique — `preflight` en `pre_tasks` qui bloque les rôles — est prouvé
par `make test-blocking` (rôle marqueur à la place des vrais rôles).

## Pourquoi `simulate` est sûr

`simulate` n'est vrai que pour le groupe `satellite_test`. Le tout premier contrôle du
`preflight` (`guard_simulate`) refuse `simulate=true` sur tout inventaire réel : un
`-e simulate=true` égaré ne peut donc pas désarmer les contrôles bloquants de prod/qual.
Ce garde-fou est lui-même testé (cas négatif ci-dessus).

## Certificats de test

`tests/gen_test_certs.sh` (lancé automatiquement par `make test`) fabrique une PKI **factice**
à trois niveaux (racine → intermédiaire → serveur) et des PFX au mot de passe factice servi
par le faux HPAM : `test/` (conforme, plus une variante à l'ancien format), `wrong/`,
`noalias/`, `noroot/`, `mismatch/` (clé non appariée, fabriquée par substitution d'un
certificat jumeau dans un PFX sans chiffrement), `garbage/`, et le certificat du faux HPAM.
Jamais commis (`.gitignore`) : un certificat jetable dans Git finit copié ailleurs. Aucun vrai
certificat ni vrai secret n'entre dans le harnais.
