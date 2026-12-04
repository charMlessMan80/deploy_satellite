# CLAUDE.md — satellite-deploy

Règles de ce dépôt. Elles priment sur toute suggestion contraire, y compris les tiennes.
Si une règle te semble mauvaise, dis-le et attends ma réponse — ne la contourne pas.

---

## Ce que fait ce dépôt

Déploie **deux serveurs Red Hat Satellite 6.19** (production + qualification) depuis des **nœuds
seed ansible-core**, un par environnement. Périmètre : installer le système, poser le paquet
`satellite`, exécuter `satellite-installer`, vérifier.

## Ce qu'il ne fait pas

- La **configuration fonctionnelle** du Satellite (organisations, repos, content views, activation
  keys, host groups, LDAPS) → autre dépôt.
- La **création des VM Hyper-V** et le layout du **disque système** → autre dépôt (Kickstart).
  Le disque de **données** (`/var/lib/pulp`, `/var/lib/pgsql`) est préparé ici, par
  `playbooks/storage.yml` (règle 1).
- Les **policies DHCP Microsoft** → autre dépôt.
- **Puppet / OpenVox** → abandonné, AAP fait la configuration.
- Toute **Capsule** → aucune n'est prévue (mono-site).

Si une demande sort de ce périmètre, dis-le au lieu de l'implémenter.

---

## Contexte d'exécution

Je développe **hors de l'infrastructure cible**. Aucun accès au cluster Hyper-V, à l'Active
Directory, au CDN Red Hat ni aux futurs Satellite. Tout doit être vérifiable en local, sans machine
cible, via le harnais de `tests/`.

Conséquence : mon vrai risque n'est pas la syntaxe Ansible, c'est de **construire une mauvaise ligne
`satellite-installer`** et de ne le découvrir qu'en production. Le harnais de stubs est la partie la
plus importante du dépôt, pas un bonus.

---

## Architecture (contraintes fixées, ne pas rediscuter)

| | |
|---|---|
| OS | RHEL 9, dernière mineure |
| DNS | Active Directory — Satellite en `unmanaged` |
| DHCP | Microsoft — Satellite en `unmanaged` |
| PXE | Satellite fait TFTP + HTTPBoot + Discovery + BMC |
| Config management | AAP — pas de Puppet |
| `--tuning` | `default` dans les deux environnements |

`--tuning default` est un choix délibéré : les profils supérieurs ne servent qu'au-delà de 5000
hôtes. Sur-allouer les workers Puma/Dynflow dégrade les performances. Ne propose pas `medium`.

**Options de l'installer imposées** — toute modification doit être validée par moi :
```
--foreman-proxy-dns false          --foreman-proxy-dhcp false
--foreman-proxy-tftp true          --foreman-proxy-httpboot true
--foreman-proxy-puppet false       --foreman-proxy-puppetca false
--foreman-proxy-plugin-remote-execution-script-mode pull-mqtt
--enable-foreman-plugin-discovery  --foreman-proxy-bmc true
--tuning default
```

---

## Règles non négociables

### Sécurité des opérations

1. **Seul `roles/storage` crée des systèmes de fichiers, et seulement sous ces garde-fous.** Un
   rôle capable de formater `/var/lib/pulp` peut détruire 500 Go de contenu sur un re-run mal
   ciblé. Aucun autre rôle ne fait de `mkfs`, `pvcreate`, `lvcreate` ni `parted` : ils
   **vérifient**. `roles/storage` est joué **uniquement** par `playbooks/storage.yml`, jamais
   par `deploy_satellite.yml`, et :
   - agit sur le seul périphérique désigné **explicitement** par `storage_device` (aucune
     détection automatique) ;
   - **refuse** toute signature existante (partition, système de fichiers, PV, tout ce que
     `wipefs` voit), tout montage, toute entrée fstab existante pour ses points de montage,
     tout VG de même nom, toute taille inférieure au minimum, toute donnée déjà présente dans
     `/var/lib/pulp` ou `/var/lib/pgsql`, et tout paquet `satellite` déjà installé ;
   - **simule** par défaut (plan affiché, taille lue en octets, rien d'écrit) et n'exécute que
     sur confirmation explicite **en ligne de commande** (`-e storage_confirm=<hôte>:<disque>`),
     refusée si elle est définie dans un fichier ;
   - n'efface jamais rien ; relancé sur son propre layout, il ne change rien (idempotence).
   Le disque système (Kickstart) est hors périmètre.

2. **`satellite-installer` ne s'exécute jamais sans un `--noop` préalable**, dont le résultat est
   affiché.

3. **Deux fichiers d'inventaire séparés** : `inventory/prod.yml`, `inventory/qual.yml`. Jamais un
   fichier unique à deux groupes — un `--limit` oublié toucherait la production.

4. **`preflight` est un rôle appelé en `pre_tasks`**, pas seulement un playbook standalone. Un
   garde-fou qu'on peut oublier de lancer n'est pas un garde-fou.

5. **Jamais de modification manuelle d'un fichier géré par `satellite-installer`.** Toute option
   passe par la ligne de commande ou `custom-hiera.yaml`.

### Secrets

6. **Aucun secret dans le dépôt.** Pas de mot de passe, pas de clé privée, pas de valeur
   d'infrastructure réelle. Fournis `vault.yml.example`, jamais `vault.yml`.

7. **Le certificat serveur est un PFX (PKCS#12) fourni par la PKI, déposé hors dépôt sur le
   seed** : chemin donné par `satellite_pfx_path` (par environnement, sans valeur par défaut),
   fichier appartenant au compte qui lance le playbook, en `0600`, dans un répertoire en `0700`
   — le preflight échoue sinon. Son mot de passe est lu dans **HPAM** (jamais stocké), passé à
   openssl par stdin, jamais en argument ni en variable d'environnement. L'extraction (clé,
   certificat, chaîne intermédiaire + racine) se fait **sur la cible**, fichiers en `0600` root.
   Une clé privée dans Git, même chiffrée, voyage partout où le dépôt va. **Le vault ne contient que
   des mots de passe.**

8. **Aucune valeur propre au site dans le dépôt (public).** Elles vivent dans
   `inventory/group_vars/<groupe>/99-site.yml`, ignoré par git, déposé à la main sur le seed
   (modèles entièrement commentés : `99-site.yml.example`). Les fichiers versionnés
   (`00-main.yml`) ne contiennent que des valeurs vides ou des exemples commentés ; l'inventaire
   ne porte que des noms logiques. Le preflight échoue si une variable obligatoire reste vide
   (`check_site_vars`, liste unique `preflight_required_site_vars`) ou si un `<<...>>` subsiste
   (`check_placeholders`). `tests/test_site_vars.sh` prouve que prod et qual déclarent les mêmes
   variables, vides ; `tests/test_history_clean.sh` qu'aucune valeur réelle n'est dans
   l'historique.

### Prérequis Satellite

9. **SELinux `enforcing`** et **`crypto-policies` = `DEFAULT`** sont des contrôles **bloquants**.
   Satellite ne s'installe pas autrement, et la politique `FUTURE` n'est pas supportée. Le playbook
   **échoue** ; il ne « corrige » pas silencieusement.

10. **XFS obligatoire** sur `/var/lib/pulp` — ext4 sature les inodes à cause des liens symboliques
    de Pulp. Contrôle bloquant.

11. **Aucun agent de sécurité tiers ni durcissement non-Red Hat avant l'installation** (doc 6.19 :
    « without third-party configurations or software … including hardening »). Ce dépôt ne
    contient **aucun** rôle de durcissement : un durcissement éventuel se fait après validation
    complète et sauvegarde, hors de ce dépôt.

12. **Certificats custom dès le premier run**, validés par `katello-certs-check`. Les remplacer
    après coup impose de régénérer les certificats de tous les clients.

---

## Contrôles obligatoires du rôle `preflight`

Tous **bloquants**, sauf mention contraire :

- Variables du site renseignées (`check_site_vars`)
- **Système** : RAM ≥ 18 432 Mio (90 % de 20 Gio, seuil de refus de l'installer), ≥ 4 CPU,
  swap ≥ 4 Gio, RHEL 9 x86_64, espace libre agrégé par système de fichiers (`/usr` 10 Gio,
  `/var/log` 10 Gio, `/opt/puppetlabs` 0,5 Gio), `/tmp` sans `noexec`, `hostname` =
  `hostname -f` = FQDN en minuscules, locale UTF-8 dans la session Ansible, aucun compte
  système Satellite fourni par SSSD. Mémoire dynamique Hyper-V : contrôle **manuel**
  (FIRST-DEPLOY), aucune détection fiable depuis l'invité.
- **Horloge synchronisée** (`chronyc tracking` : Leap status Normal, décalage < 1 s). chrony
  appartient à rhel_post_install : ce dépôt ne le configure pas, il le vérifie.
- FQDN résolvable **en direct et en inverse** (le PTR, pas seulement le A record) ; **alias**
  résolu vers la même adresse
- Racine de la chaîne du PFX **ancre active** du magasin de confiance de la cible
- Le playbook tourne **depuis le seed de l'environnement ciblé** : compare le hostname réel du nœud
  de contrôle (`hostname -f` délégué à `localhost`) à `expected_seed` défini en `group_vars`. Une
  variable `seed_node` documentaire ne suffit pas — elle n'empêche pas de lancer la prod depuis le
  seed de qualif, qui est exactement l'accident à rendre impossible.
- **PFX conforme** : droits (compte courant, `0600`, répertoire `0700`), déchiffrable avec le
  secret HPAM, clé ↔ certificat, **SAN contenant exactement le FQDN et l'alias** (et le CN),
  chaîne intermédiaire + racine qui vérifie le certificat, non expiré. Un certificat de qualif
  posé sur la prod est une erreur silencieuse jusqu'au premier client qui refuse la connexion.
  `satellite_fqdn` est toujours le nom du serveur, jamais l'alias.
- `satellite-installer` **jamais exécuté** : absence de `.installed` et de `last_scenario.yaml`
  dans `/etc/foreman-installer/scenarios.d/`. Si l'un existe, la VM n'est pas vierge — refuse de
  continuer plutôt que de tenter un nettoyage. **`satellite-answers.yaml` n'est PAS un marqueur** :
  le RPM le livre, il existe dès l'installation du paquet.
- Montages `/var/lib/pulp` et `/var/lib/pgsql` : présents, `fstype == xfs`, taille ≥ minimum,
  périphérique distinct de `/`
- SELinux enforcing, crypto-policy DEFAULT
- Aucun placeholder `<<...>>` non résolu
- Débit disque sur `/var/lib/pulp` ≥ 80 Mo/s → **avertissement**, pas blocage

---

## Harnais de test (`tests/`)

Le dépôt doit être validable sans machine cible.

- **Gates statiques** : `yamllint` + `ansible-lint` + `--syntax-check`, enchaînés par `./lint.sh`.
- **Conteneur AlmaLinux 9 avec ansible-core 2.14** (`Containerfile`), la version du seed : les
  suites tournent **dans** ce conteneur (`make test` → `tests/run_in_container.sh`), qui sert
  aussi de cible simulée (`tests/inventory/container.yml`, connection `local`). Elles refusent
  de tourner sur le poste ou avec une autre version d'ansible-core
  (`tests/lib/require_container.sh`). UBI 9 a été abandonné : il ne fournit pas tous les
  paquets nécessaires.
- **Stubs** (`tests/stubs/`) : faux `satellite-installer`, `satellite-maintain`,
  `subscription-manager`, `katello-certs-check`, commandes disque (`storage-stub`), `chronyc`,
  et stubs transparents (`hostname`, `locale`, `getent`) qui **journalisent leurs arguments** et
  renvoient un code ou une sortie configurable. Activés par `simulate: true` + `PATH` préfixé.
  Faux services HTTPS (`tests/fixtures/`) : HPAM et API Foreman, PKI de test.
- **`test_installer_args.sh`** : assertions sur la ligne `satellite-installer` générée, **pour les
  deux environnements**. C'est le test qui compte le plus.
- **Suites obligatoires** (liste canonique : `tests/run_all.sh`, ROUGE si l'une manque) :
  variables (`test_vars_symmetry`, `test_site_vars`), `test_preflight_negatives` (chaque
  contrôle bloquant), `test_certificates`, `test_subscription`, `test_installer_args`,
  `test_post_checks`, `test_hpam_read`, `test_storage`, `test_pretask_blocking`,
  `test_run_wrapper` (`run.sh` : options transmises, inventaire sans hôte refusé),
  `test_no_secrets`, `test_no_devpaths`, `test_history_clean` (motifs locaux, jamais commis).
  Il n'y a **pas** de `test_placeholders.sh` : les placeholders et variables vides sont refusés
  au déploiement par le preflight (`check_site_vars`, `check_placeholders`), et
  `test_site_vars.sh` prouve que les fichiers versionnés n'en portent aucune valeur.

Si `--check` est structurellement impossible sur une tâche, `check_mode: false` **avec un
commentaire justifiant ce cas précis**. Pas de `check_mode` posé au hasard pour faire taire une
erreur.

---

## Comment tu travailles

- **Ne devine jamais un nom de module, d'option ou de collection.** Les options de
  `satellite-installer` et les collections Ansible changent d'une version mineure à l'autre. Si tu
  n'es pas certain, écris `# À VÉRIFIER : <ce dont tu doutes>` et continue. **Une option inventée qui
  a l'air correcte est pire qu'un TODO honnête.**

- **Une chose à la fois.** Ne génère pas 40 fichiers d'un coup. Un rôle, je relis, on continue.

- **Pose des questions plutôt que de combler un blanc.** Si ce document ne tranche pas un choix,
  demande. Ne produis pas une hypothèse silencieuse cohérente avec elle-même.

- **Applique mes arbitrages tels quels.** Si tu penses qu'un est mauvais, argumente — mais ne le
  réécris pas discrètement dans le livrable suivant.

- **Commente le pourquoi, pas le quoi.** `# XFS obligatoire : ext4 sature les inodes` est utile.
  `# Installe le paquet` ne l'est pas.

- **Idempotence.** Un second run ne rapporte aucun `changed`. C'est un critère d'acceptation, pas un
  objectif.

---

## Définition du terminé

- [ ] `./lint.sh` passe
- [ ] **Idempotence par rôle** : `certificates`, `subscription`, `storage` ne rapportent aucun
      `changed` à re-application isolée dans le conteneur (testé) ; `os_prep` (`hostname`
      exige systemd, absent du conteneur) est vérifié sur la VM (FIRST-DEPLOY)
- [ ] **`deploy_satellite.yml` complet : NON idempotent par conception** — un second run échoue
      proprement à `preflight/check_pristine`, avec un `fail_msg` qui explique que c'est voulu et
      pointe vers le rebuild (VM neuve), pas vers le désarmement du contrôle
- [ ] `test_installer_args.sh` confirme la ligne attendue pour prod **et** qual
- [ ] `preflight` échoue proprement sur chacun de ses contrôles bloquants (testé)
- [ ] Aucun secret ni valeur d'infra réelle dans le dépôt
- [ ] README : déployer la qualif d'abord, la prod ensuite ; greenfield one-shot documenté
- [ ] Aucune valeur réelle dans l'historique (`test_history_clean.sh` avec la liste locale)
