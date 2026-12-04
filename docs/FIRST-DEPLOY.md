# Première mise en service — check-list manuelle

Ce dépôt est validé **hors ligne** par `make lint` + `make test`. Mais tout ce que le harnais
ne peut prouver qu'en `simulate` (stubs, pas de vraie VM) doit être **confirmé à la main sur
la première VM**. Cette liste rassemble ces angles morts, **dans l'ordre où on les rencontre**.

Règles qui ne changent pas :
- On lance **depuis la racine du dépôt**, via `./run.sh` (cf. README).
- On déploie **la qualification d'abord, la production ensuite**. On ne touche la prod qu'une
  fois la qualif validée de bout en bout.
- L'inventaire est **toujours explicite** (`-i inventory/qual.yml` ou `inventory/prod.yml`).
  ⚠️ **Ne jamais modifier `inventory/qual.yml` ni `inventory/prod.yml`** : ils ne portent qu'un
  nom logique ; le nom réel du serveur va dans `satellite_fqdn` (`99-site.yml`). 🔎
  `git status inventory/` → rien de modifié. `run.sh` refuse un inventaire sans hôte (sinon :
  « no hosts matched » et play vide terminé en succès).
- ⚠️ **Élévation** : si le compte qui lance n'a pas sudo sans mot de passe sur la cible,
  ajouter **`-K`** à **chacun des trois playbooks** — `preflight.yml`, `storage.yml`,
  `deploy_satellite.yml` — par exemple
  `./run.sh playbooks/preflight.yml -i inventory/qual.yml -K` (ou `make preflight-qual ARGS=-K`).
  `run.sh` transmet toutes les options à `ansible-playbook`. Sans `-K`, le playbook échoue
  dès sa première tâche (`check_become`), avant la collecte des faits, en disant d'ajouter
  `-K` ; « Incorrect sudo password » = mot de passe du compte **sur la cible**.

> Convention : ⚠️ = point critique, 🔎 = preuve à produire, 🧩 = `# À VÉRIFIER` du code à
> confirmer contre la vraie version 6.19 **avant la prod**.

---

## 0. Sur le seed, AVANT de lancer Ansible

Rien de tout ceci n'est testable hors ligne — le pré-vol le vérifiera, mais autant l'avoir
préparé.

1. **PFX de la PKI déposé hors dépôt** sur le seed, au chemin `satellite_pfx_path` : fichier
   du compte qui lance le playbook, `chmod 0600`, dans un répertoire `chmod 0700`. Son mot de
   passe est dans HPAM (titre complet exact et dossier : `satellite_pfx_password_hpam_*`).
   ⚠️ Le **dossier** a la forme `'domaine\NomDuCoffre'` (exemple fictif :
   `'EXEMPLE\CoffreSatellite'`), **pas** le nom du coffre seul, en guillemets simples dans
   `99-site.yml`. Même forme pour `satellite_admin_password_hpam_folder`. Une recherche à 0
   résultat signale les trois causes connues : préfixe de domaine absent, titre incomplet,
   coffre non accessible à l'opérateur.
   🔎 le preflight lit le PFX en mémoire et vérifie SAN (FQDN **et** alias), clé, chaîne
   intermédiaire + racine, validité ; il **signale** un PFX à l'ancien format (`-legacy`).
   🔎 ticket Kerberos valide sur le seed (`klist`) pour la lecture HPAM.
1-bis. ⚠️ **Confiance TLS du seed envers HPAM.** Tant que la racine de l'AC interne n'est pas
   dans le magasin de confiance du seed, **`hpam_ca_path` est en pratique nécessaire**
   (`group_vars/all/99-site.yml` : chemin d'un fichier PEM contenant cette racine). Les deux
   instances HPAM (`P` et `Q`) sont **deux serveurs distincts** : vérifier chacune séparément,
   ainsi que le service de clé d'API. 🔎 depuis le seed, pour chaque URL :
   `curl -sS -o /dev/null -w '%{http_code}\n' --cacert <hpam_ca_path> <url>` → un code HTTP
   (même 401/404), pas d'erreur de certificat. Le preflight fait ce contrôle dès son début
   (`check_hpam_tls`) et nomme l'adresse en échec. Ne jamais désactiver la vérification.
2. **Vault rempli et chiffré** : `inventory/group_vars/all/vault.yml` +
   `inventory/group_vars/satellite_{prod,qual}/vault.yml` (copiés des `.example`, complétés,
   `ansible-vault encrypt`). Aucun `<<...>>` restant.
   🔎 `ansible-vault view ...` → valeurs réelles, pas de placeholder.
3. **Variables du site** : `inventory/group_vars/{all,satellite_qual}/99-site.yml` copiés
   des `99-site.yml.example`, décommentés, renseignés (fichiers ignorés par git, jamais
   commis). 🔎 le preflight liste toute variable obligatoire restée vide (`check_site_vars`).
   ⚠️ **`hpam_environment_code`** (`P` ou `Q`, obligatoire, aucune valeur par défaut) désigne
   l'**instance HPAM qui détient les secrets de ce serveur**, pas l'environnement du serveur :
   un serveur de qualification n'a pas forcément ses secrets dans l'instance `Q`. 🔎 le
   vérifier dans HPAM avant de renseigner. Symptôme d'une erreur : clé d'API obtenue, puis
   **401 à l'ouverture de session** (le message du rôle `hpam_read` le rappelle).
4. **DNS dans l'AD** : enregistrement A **et** PTR pour le FQDN.
   🔎 `getent ahostsv4 <fqdn>` puis `getent hosts <ip>` → le PTR renvoie le FQDN.
5. **Disque de données** présent (vierge) — préparé à l'étape 1-bis — : `/var/lib/pulp` et
   `/var/lib/pgsql` montés, **XFS**, aux tailles de la matrice, sur périphérique distinct de `/`.
6. **SELinux `enforcing`**, **crypto-policy `DEFAULT`**.
6-bis. ⚠️ **Mémoire Hyper-V STATIQUE** (contrôle manuel, aucune détection fiable depuis
   l'invité) : 20 Go est exactement le minimum ; avec la mémoire dynamique, l'invité peut
   voir moins et l'installer refuse sous 90 % de 20 Gio. 🔎 côté hôte Hyper-V :
   `Get-VMMemory -VMName <vm>` → `DynamicMemoryEnabled : False`, `Startup` ≥ 20 Go.
   🔎 côté invité : `grep MemTotal /proc/meminfo` ≥ 18 874 368 kB (le preflight le vérifie).
7. Le playbook tourne **depuis le bon seed** (`hostname -f` == `expected_seed`).

---

## 1. Pré-vol — bloquant, aucune modification

```bash
./run.sh playbooks/preflight.yml -i inventory/qual.yml
```

C'est la **première fois** que ces contrôles s'exécutent pour de vrai (en `simulate` ils
étaient sautés) : seed, DNS A+PTR, montages XFS, SELinux, crypto-policy, débit disque.

🔎 `PLAY RECAP` → `failed=0`. Si un contrôle échoue, **corriger avant de déployer** — le
pré-vol ne modifie rien, un échec ici ne coûte qu'un re-run.
- Le **débit disque `/var/lib/pulp`** n'est qu'un avertissement (< 80 Mo/s). À noter si présent :
  les publications de content views seront lentes.

---

## 1-bis. Stockage dédié — UNE fois, quand le disque de données est arrivé

Le preflight échoue à `check_mounts` tant que `/var/lib/pulp` et `/var/lib/pgsql` n'existent
pas : c'est attendu. Tout ce qui le précède (seed, DNS, PFX/HPAM, VM vierge) est déjà validé.

1. 🔎 Identifier le disque **sur la VM** : `lsblk -b` — disque entier, vierge, de la taille
   demandée (Qualification ≥ 349 Gio, production ≥ 599 Gio). Le renseigner dans
   `storage_device` (99-site.yml). Aucune détection automatique.
2. **Simulation** (défaut, n'écrit rien) — lire le PLAN et la taille en octets :
   ```bash
   ./run.sh playbooks/storage.yml -i inventory/qual.yml
   ```
3. **Exécution** — confirmation à retaper, en ligne de commande uniquement :
   ```bash
   ./run.sh playbooks/storage.yml -i inventory/qual.yml -e storage_confirm=satellite-qual:<disque>
   ```
   🔎 `lsblk -f <disque>` → `vg_satellite-pgsql` et `vg_satellite-pulp` en XFS, montés ;
   `grep UUID= /etc/fstab` ; `ls -Zd /var/lib/pulp /var/lib/pgsql` (contextes SELinux).
   🧩 Seul ce passage exerce les vraies commandes (`pvcreate`, `lvcreate`, `mkfs.xfs`,
   `mount`, `restorecon`) : le harnais n'a que des stubs (pas de périphérique de boucle).
4. Relancer la simulation : « aucune modification » attendue (idempotence).
5. Relancer le **preflight** : `check_mounts` doit maintenant passer.

---

## 2. Déploiement

```bash
./run.sh playbooks/deploy_satellite.yml -i inventory/qual.yml
```

Le pré-vol rejoue d'abord (en `pre_tasks`) : s'il échoue, **aucun rôle ne tourne**. Puis, dans
l'ordre, les étapes ci-dessous — chacune **non couverte hors ligne**.

### 2a. `os_prep` — exige systemd (jamais testé hors ligne)

- Paquets de base installés. 🔎 `rpm -q sos hyperv-daemons`.
- Hostname == FQDN. 🔎 `hostname -f`.
- chrony : **non modifié** (rhel_post_install en est propriétaire). Le preflight a déjà
  exigé une horloge synchronisée (`chronyc tracking` : Leap status Normal, décalage < 1 s).

### 2b. `certificates`

- PFX copié puis extrait sur la cible dans `/root/certs` (`0700`) : `server.key`,
  `server.crt`, `ca-bundle.crt` en `0600` root. 🔎 `ls -la /root/certs`.
  (`katello-certs-check` n'est pas ici : il est livré par le paquet `satellite` et tourne
  dans `satellite_installer`, voir 2d.)
- 🧩 Si le preflight a signalé un PFX à l'ancien format : l'extraction `-legacy` a-t-elle
  réussi sur la cible (fournisseur legacy d'openssl présent sur RHEL 9) ?

### 2c. `subscription` — exige le réseau CDN (jamais testé réel)

- Enregistrement CDN : normalement **déjà fait** par la préparation du serveur → sauté, aucune
  clé d'activation requise. 🔎 `subscription-manager identity` → org attendu.
- 🧩 **Les 4 repos exacts** activés — les noms changent selon la version :
  🔎 `subscription-manager repos --list-enabled` doit lister exactement
  `rhel-9-for-x86_64-baseos-rpms`, `...-appstream-rpms`, `satellite-6.19-for-rhel-9-x86_64-rpms`,
  `satellite-maintenance-6.19-for-rhel-9-x86_64-rpms`. **Si un nom diffère, corriger
  `roles/subscription/defaults/main.yml` avant la prod.**
- `dnf update` complet appliqué. 🔎 `dnf history`. 🧩 `needs-restarting` présent (dnf-utils) ;
  reboot si le noyau a changé.

### 2d. `satellite_installer` — ⚠️ POINT DE NON-RETOUR

- `dnf install satellite`. 🔎 `rpm -q satellite` ;
  🔎 `ls -la /etc/foreman-installer/scenarios.d/` → `satellite-answers.yaml` présent, **ni
  `.installed` ni `last_scenario.yaml`** (sinon les marqueurs retenus sont faux : STOP).
- **`katello-certs-check` réel** (plus le stub). 🔎 « Validation succeeded ».
  🧩 confirmer si `-t satellite` est requis en 6.19 (`katello-certs-check -h`).
- 🧩 **Discovery** : `satellite-installer --full-help | grep -i discovery`. Si
  `--enable-foreman-plugin-discovery` n'existe pas, passer `satellite_enable_discovery_plugin`
  à `false` AVANT le run réel (le `--noop` échouerait sur une option inconnue).
- 🔎 Le preflight a affiché le **libellé définitif de l'organisation** : le relire. 🧩 Après
  l'installation, comparer au libellé réel (`hammer organization list`) : la règle de
  dérivation reproduite vient de la branche master de Katello.
- Le **`--noop` s'affiche AVANT le run réel** : **lire le plan** avant de laisser continuer.
- `satellite-installer` réel s'exécute (le paquet `satellite` n'existe pas en conteneur, d'où
  l'absence de test hors ligne).
- 🧩 Confirmer les noms d'options du code contre la vraie 6.19 **avant la prod** :
  `--scenario satellite`, `--foreman-initial-organization/-location`,
  `--certs-server-cert/-key/-ca-cert`,
  `--foreman-proxy-plugin-remote-execution-script-mode pull-mqtt` (tous présents dans la doc
  6.19, source AsciiDoc ; à voir dans `--full-help`).
- **Mot de passe admin** : l'installer reçoit un mot de passe **jetable** aléatoire ; juste
  après, le vrai (HPAM, `satellite_admin_password_hpam_*`) est posé par l'API
  (`PUT /api/users/:id`), puis vérifié : le vrai ouvre une session, le jetable est refusé.
  🧩 confirmer sur la VM que l'API 6.19 accepte `user[current_password]` (code Foreman
  3.18 ; pas de doc 6.19 lue). 🔎 `stat -c '%U %a' /etc/foreman-installer/scenarios.d/satellite-answers.yaml`
  → `root 600` (contrôlé, bloquant).
- ⚠️ **À partir d'ici, la VM n'est plus vierge** : `last_scenario.yaml` (dès le début du run
  réel) puis `.installed` (run réussi) existent dans `/etc/foreman-installer/scenarios.d/`.
  🧩 Confirmer ces deux marqueurs sur la VM : `ls -la /etc/foreman-installer/scenarios.d/`
  juste après `dnf install satellite` (attendu : `satellite-answers.yaml` présent, AUCUN des
  deux marqueurs), puis après l'installer (attendu : les deux). Un nouveau
  `deploy_satellite.yml` **échouera volontairement à `preflight/check_pristine`**.
  **Un échec après cette étape impose un REBUILD (VM neuve, Kickstart), pas un re-run.**
  Ne jamais désarmer `check_pristine` pour « repasser ».

### 2e. `post_checks` — dernier rempart (réel)

- 🔎 `satellite-maintain health check` → rc 0. `satellite-maintain service status` → rc 0.
- 🔎 `/api/status` → 200 **et** statut sain. 🧩 confirmer le champ exact renvoyé en 6.19 :
  `curl -s https://<fqdn>/api/status` → `"result":"ok"` attendu (code amont Foreman 3.18).
- 🔎 Ports en écoute : `ss -tlnp` → 443, 8000, MQTT ; `ss -ulnp` → 69 (TFTP).
  🧩 **MQTT : 1883 ou 8883 ?** `ss -tlnp | grep mosquitto`. Le code attend 8883 ; la doc 6.19
  et le module amont indiquent 1883. Si 1883 : corriger `post_checks_ports_tcp` (le contrôle
  est bloquant et échouera sinon, APRÈS l'installation — sans dommage, mais le run sera rouge).

---

## 3. Production — seulement après qualif validée

Rejouer **0 → 2** avec `-i inventory/prod.yml`. Les `# À VÉRIFIER` (🧩) doivent avoir été
**tranchés en qualif** : on ne découvre pas un mauvais nom d'option de l'installer sur la prod.

---

## Récapitulatif : le point de non-retour

| Étape | Un échec coûte |
|---|---|
| 0 → pré-vol → `os_prep`, `certificates`, `subscription` | un **re-run** (après correction) |
| **`satellite_installer` (run réel)** | à partir d'ici, un **rebuild** (VM neuve) — `pristine` bloque tout re-run |

Échouer **tôt** (cert invalide, mauvais repo, DNS manquant) coûte un re-run. Échouer **tard**
(après l'installer) coûte une VM. C'est pourquoi `certificates` passe avant `subscription`, et
pourquoi tout est vérifié avant que l'installer ne touche la base.

---

## Les `# À VÉRIFIER` à confirmer sur la première VM

Rassemblés ici pour ne pas les rater — tous à trancher **en qualif**, avant la prod :

- **Repos RHSM** (4 noms exacts) — `roles/subscription/defaults/main.yml`.
- **Options `satellite-installer`** : scénario, `--certs-server-*`, mode remote-execution —
  `roles/satellite_installer/defaults/main.yml`.
- **`katello-certs-check`** : option `-t satellite` requise ? — `roles/satellite_installer/tasks/main.yml`.
- **Discovery** : `--enable-foreman-plugin-discovery` existe-t-elle ? — `satellite_enable_discovery_plugin`.
- **Marqueurs** `.installed` / `last_scenario.yaml` — `installer_scenarios_dir` (group_vars/all).
- **`/api/status`** : champ exact du statut sain — `roles/post_checks/tasks/main.yml`.
- **Port MQTT** 1883 ou 8883 — `roles/post_checks/defaults/main.yml`.
- **`needs-restarting`** présent (dnf-utils) — sinon l'ajouter aux paquets de base d'`os_prep`.
