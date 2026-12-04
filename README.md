# satellite-deploy

Déploie deux serveurs **Red Hat Satellite 6.19** — production et qualification — depuis des
nœuds seed ansible-core (un par environnement). Périmètre : préparer le système, poser le
paquet `satellite`, exécuter `satellite-installer`, vérifier. La **configuration
fonctionnelle** (organisations, content views, activation keys, host groups) est **hors
périmètre** (autre dépôt).

## Contrat d'exécution : toujours depuis la racine

Ansible ne lit `ansible.cfg` que dans le **répertoire de lancement** (il ne remonte pas
l'arborescence). Lancé depuis un sous-dossier, `ansible.cfg` est ignoré, `roles_path` n'est
pas appliqué et les rôles deviennent introuvables. **Lance toujours depuis la racine du
dépôt** — c'est aussi ce que fait AAP (le CWD y est la racine du projet).

Ce contrat est rendu **exécutable**, pas seulement documenté :

- **`./run.sh`** fait `cd` à la racine avant d'invoquer Ansible. À utiliser au quotidien :
  ```bash
  ./run.sh playbooks/preflight.yml -i inventory/qual.yml
  ./run.sh playbooks/deploy_satellite.yml -i inventory/prod.yml
  ```
- Le rôle **`preflight`** échoue tôt, avec un message explicite, si le CWD n'est pas la
  racine (protège les invocations directes qui contournent `run.sh`).

**Élévation de privilèges** : les trois playbooks (`preflight.yml`, `storage.yml`,
`deploy_satellite.yml`) s'exécutent en `become`. Si le compte qui les lance n'a pas sudo sans
mot de passe sur la cible, ajoute **`-K`** (`--ask-become-pass`) — `run.sh` transmet toutes
les options à `ansible-playbook` telles quelles, `make` via `ARGS=-K` :
```bash
./run.sh playbooks/preflight.yml -i inventory/qual.yml -K
make preflight-qual ARGS=-K
```
Sans moyen d'élévation, chaque playbook échoue **dès sa première tâche**, avant la collecte des
faits, avec un message qui dit d'ajouter `-K` (`preflight/check_become`).

L'inventaire est **toujours explicite** (`-i inventory/prod.yml` ou `inventory/qual.yml`) :
aucun inventaire par défaut, pour ne jamais toucher la production par accident. `run.sh`
refuse un lancement sans `-i`, et un inventaire (ou un `--limit`) qui ne désigne **aucun
hôte** : sans ce refus, `ansible-playbook` termine « no hosts matched » en succès, play vide.
`inventory/prod.yml` et `inventory/qual.yml` **ne se modifient pas** : les valeurs du site
vont dans `inventory/group_vars/<groupe>/99-site.yml`.

## Ordre de déploiement

On déploie **la qualification d'abord, la production ensuite**. Chaque déploiement lance
d'abord le pré-vol (`preflight`, appelé aussi en `pre_tasks`), qui échoue avant toute
modification si un prérequis manque.

```bash
# 1. Qualification : pré-vol, stockage dédié (une fois : simulation, puis exécution
#    confirmée), pré-vol de nouveau, déploiement — détail dans docs/FIRST-DEPLOY.md
./run.sh playbooks/preflight.yml        -i inventory/qual.yml
./run.sh playbooks/storage.yml          -i inventory/qual.yml
./run.sh playbooks/storage.yml          -i inventory/qual.yml -e storage_confirm=satellite-qual:<disque>
./run.sh playbooks/preflight.yml        -i inventory/qual.yml
./run.sh playbooks/deploy_satellite.yml -i inventory/qual.yml

# 2. Seulement après validation : la production
./run.sh playbooks/preflight.yml        -i inventory/prod.yml
./run.sh playbooks/deploy_satellite.yml -i inventory/prod.yml
```

> `deploy_satellite.yml` lance d'abord `preflight` en `pre_tasks` : s'il échoue, aucun rôle
> ne tourne.

## Greenfield one-shot : le playbook complet n'est PAS idempotent, et c'est voulu

`deploy_satellite.yml` installe un Satellite **sur une VM vierge, une seule fois**. Le pré-vol
(`preflight/check_pristine`) **refuse de tourner** si `satellite-installer` a déjà été exécuté
(présence de `.installed` ou de `last_scenario.yaml` dans `/etc/foreman-installer/scenarios.d/`
— pas de `satellite-answers.yaml`, que le RPM livre avant tout run). C'est une **sécurité dure** : elle empêche de relancer
l'installer sur un Satellite déjà configuré, l'un des scénarios les plus destructeurs.

Conséquence assumée : **relancer `deploy_satellite.yml` sur une machine déjà installée échoue,
volontairement.** Ce n'est pas un bug à contourner.

- Pour **réinstaller** : reconstruire une VM neuve (Kickstart), puis relancer. **Jamais**
  désarmer `check_pristine`.
- Pour **reconfigurer** un Satellite existant : passer par `satellite-installer` directement,
  hors de ce dépôt.

L'idempotence existe **au niveau de chaque rôle** — aucun `changed` à re-application isolée :
`certificates`, `subscription`, `storage` testés dans le conteneur, `os_prep` vérifié sur la VM —
pas au niveau du playbook complet.

> **Première VM ? Lis [docs/FIRST-DEPLOY.md](docs/FIRST-DEPLOY.md).** C'est la check-list
> ordonnée de tout ce que le harnais hors-ligne ne peut pas prouver et qu'il faut vérifier à
> la main (register CDN, `hostname` sous systemd, `/api/status`, ports, noms
> d'options `# À VÉRIFIER`), avec le point de non-retour de l'installer.

## Tester en local (sans machine cible)

Tout est validable hors ligne. Voir [tests/README.md](tests/README.md) pour le détail et le
tableau de couverture (ce qui est testé, et ce qui ne l'est pas).

```bash
make test          # toutes les suites, dans le conteneur AlmaLinux 9 / ansible-core 2.14
make lint          # yamllint + ansible-lint + syntax-check
make help          # liste des cibles
```

## Variables du site : hors du dépôt

Le dépôt est **public** : aucun nom de serveur, domaine, IP ni nom de coffre n'y figure.
L'inventaire ne porte que des noms logiques (`satellite-qual`, `satellite-prod`) ; la
connexion se fait sur `satellite_fqdn`. Les valeurs du site vont dans
`inventory/group_vars/<groupe>/99-site.yml` (ignoré par git), sur le seed, à partir des
modèles `99-site.yml.example`. Les fichiers versionnés s'appellent `00-main.yml` : Ansible
charge un dossier `group_vars` par ordre alphabétique, `99-site.yml` passe donc après et
l'emporte.

## Secrets

Aucun secret dans le dépôt. Les mots de passe passent par `ansible-vault` (voir
[inventory/group_vars/all/vault.yml.example](inventory/group_vars/all/vault.yml.example)) ;
le `vault.yml` déchiffré est gitignoré. Le vault ne sert plus qu'à l'enregistrement RHSM d'un
serveur non préparé. Le **mot de passe admin** vient de HPAM : l'installer reçoit un jetable
aléatoire, le vrai est posé par l'API juste après. Le **certificat serveur** est un PFX déposé hors dépôt
sur le seed (jamais dans Git, même chiffré) ; son mot de passe est lu dans HPAM au moment du
déploiement et n'est jamais stocké.
