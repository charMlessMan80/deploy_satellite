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
| `certs_owner` / `certs_group` | poser des certs sans root dans le conteneur | `root` | `roles/certificates/tasks/main.yml` |
| `manage_os_updates` | désactiver `dnf update` + reboot dans le conteneur sans repos | `true` | `roles/subscription/tasks/main.yml` |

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
| `certificates` | `certs_owner`/`certs_group` | oui |
| `subscription` | `manage_os_updates` | oui |
| `satellite_installer` | — (aucune var de commodité) | s.o. |
