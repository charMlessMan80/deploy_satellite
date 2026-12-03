# Motifs de conception — satellite-deploy

Règles transverses issues d'erreurs réelles. À appliquer par défaut, pas à rediscuter au
cas par cas.

## 1. Verrou de commodité de test

**Toute variable qui n'existe que pour la commodité du harnais doit être verrouillée hors
du harnais par une assertion.**

Un défaut sûr n'est pas une garantie : tant que la variable existe, elle peut être
surchargée sur une vraie cible et y dégrader la sécurité ou le comportement. On inverse
donc la logique — au lieu d'espérer que personne ne la surcharge en prod, on **interdit**
la surcharge partout sauf pour le groupe `satellite_test`.

Forme canonique de l'assertion :

```yaml
- name: "Verrou : <var> de test interdite hors du harnais"
  ansible.builtin.assert:
    that: >-
      <condition de valeur sûre>
      or inventory_hostname in (groups['satellite_test'] | default([]))
    fail_msg: "<var>=... sur un hôte réel. Interdit : <conséquence>. Retire-la."
    quiet: true
```

Instances actuelles :

| Variable | Existe pour | Valeur sûre exigée hors harnais | Verrou |
|---|---|---|---|
| `simulate` | remplacer les commandes réelles par des stubs | `false` | `roles/preflight/tasks/guard_simulate.yml` |
| `manage_os_updates` | désactiver `dnf update` + reboot dans le conteneur sans repos | `true` | `roles/subscription/tasks/main.yml` |
| `satellite_package_install` | ne pas installer le paquet `satellite` dans le conteneur sans repos Satellite | `true` | `roles/satellite_installer/tasks/main.yml` |

**Quand tu ajoutes une variable de ce type, ajoute son verrou dans le même commit et sa
ligne dans ce tableau.** C'est un réflexe, pas une décision.

## 2. Stubs et PATH préfixé

Les commandes externes (`satellite-installer`, `katello-certs-check`,
`subscription-manager`, `satellite-maintain`) ne sont jamais appelées pour de vrai dans le
harnais. Sous `simulate`, la tâche préfixe `stubs_dir` au `PATH` via un `environment`
calculé ; le stub journalise ses arguments et renvoie un code de sortie pilotable par un
fichier de contrôle voisin. C'est ainsi qu'on teste **la ligne de commande construite**,
là où le risque d'erreur est le plus élevé.

## 3. Contrôle vs réparation : ne jamais les deux

Un prérequis vérifié en bloquant par `preflight` (SELinux enforcing, crypto-policy DEFAULT)
ne doit être « réparé » par aucun rôle. Un dépôt qui à la fois refuse et répare la même
chose est un dépôt dont personne ne sait ce qu'il fait. Si un prérequis est faux, on
**échoue** — sa fausseté est le signe d'une cible altérée, pas une dérive à corriger.

## 4. `simulate` décide le COMMENT, jamais le SI

**`simulate` ne décide jamais *si* une tâche de production s'exécute, seulement *comment*
elle s'exécute** (stub vs binaire réel, PATH préfixé). Toute tâche qu'on veut pouvoir
désactiver a sa **propre variable dédiée**, verrouillée selon le motif §1.

Usages légitimes de `simulate` :
- préfixer `stubs_dir` au PATH (le *comment*) ;
- sauter une **vérification** structurellement impossible en conteneur (SELinux, montages
  XFS, DNS de l'AD) — `guard_simulate` garantit que ça n'arrive jamais sur un hôte réel.

Usage INTERDIT : gouverner l'exécution d'une **mutation de production** (ex. `dnf update`).
Le vrai motif de désactivation n'est pas « je suis en simulation » mais un fait concret
(« ce conteneur n'a pas de repos » → `manage_os_updates`). Nomme la chose pour ce qu'elle est :
une variable qui dit « bac à sable » n'est pas une variable qui dit « ne patche pas ».

## 5. Les verrous sont les toutes premières tâches d'un rôle

**Une assertion de verrouillage (§1) est la première tâche du rôle — avant tout `set_fact`,
toute dérivation `vars:`, toute lecture de fichier.** Un rôle vérifie qu'il a le droit de
tourner *avant* de faire quoi que ce soit.

Sinon le rôle travaille (dérive, lit, enregistre) avant d'avoir validé ses préconditions, et
l'ordre crée une dépendance implicite fragile. Observé une fois : `_subscription_env`
(role `vars/main.yml`) s'évaluait avant le verrou `manage_os_updates` — masqué seulement par
`guard_simulate`. Attention particulière aux `vars/main.yml` de rôle : résolus paresseusement,
ils plantent à la **première référence**, qui doit donc venir après le verrou.

| Rôle | Verrou | En 1ʳᵉ tâche |
|---|---|---|
| `preflight` | `check_cwd` + `guard_simulate` | oui |
| `certificates` | — (aucune var de commodité) | s.o. |

`certs_owner`/`certs_group` (verrou qui interdisait une clé privée non-root sur un hôte réel)
ont été **supprimées avec leur surface** : `owner: root` est écrit en dur, une garde statique
(`tests/test_certificates.sh`) échoue si un owner/group paramétrable réapparaît, et l'état final
sur la cible est **contrôlé en bloquant** (`roles/certificates/tasks/verify_perms.yml` : clé,
certificat, chaîne, PFX en 0600 root, répertoire 0700 root), avec son cas négatif.
| `subscription` | `manage_os_updates` | oui |
| `satellite_installer` | `satellite_package_install` | oui |

## 6. Un chemin vers du contenu du dépôt se DÉRIVE, il ne se fige pas

**Toute variable qui pointe du contenu du dépôt (fixtures de test, stubs, playbooks) se
dérive de son ancrage runtime — jamais un chemin absolu écrit en dur.** Un chemin absolu est
par nature lié à une machine : il ne survit ni au clone ni au renommage du dépôt.

3ᵉ occurrence de la famille « le chemin n'a pas suivi le déplacement » : après le renommage
`claude_satellite` → `deploy_satellite`, `certs_src_dir` et `stubs_dir` du double de test
pointaient encore `/home/<dev>/.../claude_satellite/tests/...` — un dossier qui n'existe plus,
d'où 6 suites rouges. Les deux premières occurrences étaient de la même forme.

Deux pièges, tranchés une fois pour toutes :

- **L'ancrage est `inventory_dir`, pas `playbook_dir`.** Les suites jouent un playbook sonde
  créé par `mktemp` dans `/tmp` : son `playbook_dir` vaut `/tmp`. `inventory_dir`, lui, suit
  l'inventaire d'où viennent les group_vars (`tests/inventory/`) — stable quel que soit le
  playbook. Prouve la dérivation (elle pointe sur un dossier réel), ne la suppose pas.
- **Le garde-fou attrape la FAMILLE, pas l'instance.** `tests/test_no_devpaths.sh` refuse
  *tout* chemin absolu dans les group_vars (réels + test) **sauf** les destinations-cible
  explicitement autorisées ; il ne recherche jamais un nom de dossier de dev précis (pas de
  `grep « claude_satellite »`, qui ne ferait que corriger la dernière guerre). La seule
  comparaison de chaînes est l'allowlist de ces dests (`/root/certs`,
  `/etc/foreman-installer/...`, `/tmp/*-test*`) ; chaque entrée est un acte délibéré (comme
  `REQUIRED_SUITES`), pas un oubli.
- **L'allowlist est le maillon faible, donc elle s'auto-contrôle.** Aucune de ses entrées ne
  peut être sous `/home`/`/Users` (où vivent les checkouts) : y glisser un chemin de dev pour
  faire taire le test réarmerait le bug. Ce méta-contrôle rend le contournement **bruyant**
  (il faut aussi désarmer l'auto-contrôle), pas impossible — aucun garde-fou ne se protège à
  l'infini ; le dernier rempart reste la revue du diff.
