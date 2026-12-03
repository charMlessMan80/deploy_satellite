# Environnement d'exécution du HARNAIS DE TEST — AlmaLinux 9 + ansible-core 2.14.
#
# POURQUOI AlmaLinux 9 (et plus UBI 9) :
#   - UBI n'expose qu'un sous-ensemble de BaseOS/AppStream : plusieurs paquets dont les rôles
#     ont besoin (ansible-core du système, lvm2, xfsprogs…) n'y sont pas ;
#   - AlmaLinux 9 est binairement compatible RHEL 9 et fournit, dans AppStream, le MÊME
#     ansible-core que le seed (2.14.x sur Python 3.9).
#
# POURQUOI ansible-core 2.14 DANS l'image : c'est la version du nœud de contrôle (seed).
# Un test vert sur un ansible-core plus récent ne prouve rien pour le seed — deux bugs
# d'échappement Jinja propres à cet écart de version ont déjà été trouvés dans un dépôt voisin.
# La construction ÉCHOUE si AppStream ne fournit plus une 2.14 : on veut le savoir, pas
# tester silencieusement sur une autre version.
#
# Les suites tournent DANS ce conteneur (tests/run_in_container.sh), en connection=local :
# la « cible » est le conteneur lui-même. Les rôles qui modifient le système (fichiers sous
# /tmp, /root, paquets…) modifient donc le conteneur jetable, jamais le poste de dev.
#
# Le paquet `satellite` n'est PAS ici et ne peut pas y être : il n'existe que dans les repos
# Satellite du CDN Red Hat. satellite-installer, subscription-manager, katello-certs-check et
# satellite-maintain sont remplacés par les stubs de tests/stubs/ (PATH préfixé sous
# simulate), montés avec le dépôt au run, jamais installés dans l'image.
#
# CONTENEUR NON PRIVILÉGIÉ, PAS de systemd (PID 1) : un test qui exige --privileged ne tourne
# pas sur la plupart des CI. Conséquence assumée (cf. tests/README.md) : `hostname` et
# `service: chronyd` d'os_prep ne sont pas exerçables ici.

FROM quay.io/almalinuxorg/almalinux:9

# ansible-core : 2.14.x d'AppStream (version du seed).
# openssl     : génération des certificats/PFX de test, lecture CN/SAN.
# iproute     : `ss` (post_checks).
# python3-gssapi : requis par uri/use_gssapi (rôle hpam_read), comme sur le seed.
# git : contrôle de l'historique (tests/test_history_clean.sh).
# procps-ng, hostname, findutils, diffutils : utilitaires appelés par les suites.
RUN dnf -y install --nodocs ansible-core python3 python3-gssapi openssl iproute procps-ng \
      hostname findutils diffutils git-core \
    && dnf clean all

RUN ansible --version | head -1 | grep -q 'core 2\.14\.' \
    || { echo "ansible-core 2.14 introuvable dans AppStream : le harnais ne testerait plus la version du seed" >&2; exit 1; }

USER root
WORKDIR /repo
CMD ["sleep", "infinity"]
