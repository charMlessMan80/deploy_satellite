# Cible SIMULÉE du harnais de test — un RHEL 9 NU (UBI 9), jamais un vrai Satellite.
#
# POURQUOI le paquet `satellite` n'est PAS ici et ne PEUT PAS y être :
#   - il n'existe que dans les repos Satellite du CDN Red Hat, inaccessibles depuis UBI
#     (UBI n'expose que baseos/appstream publics, pas de repo Satellite) ;
#   - il tire Foreman, Katello, Pulp, PostgreSQL, Candlepin — des centaines de dépendances
#     conçues pour une VM, pas pour une image de conteneur.
# Donc les commandes réelles (satellite-installer, subscription-manager, katello-certs-check,
# satellite-maintain) sont remplacées par les stubs de tests/stubs/, injectés via le PATH au
# RUN (montés en volume, cf. tests/container_integration.sh), JAMAIS installés dans l'image :
# l'image doit rester un RHEL nu, pour tester ce qu'on déploiera vraiment.
#
# CONTENEUR NON PRIVILÉGIÉ, PAS de systemd (PID 1). Choix délibéré : passer à
# registry.access.redhat.com/ubi9/ubi-init (systemd en PID 1) exigerait --privileged ou un
# jeu de capacités + cgroups montés, que beaucoup de runners CI INTERDISENT. Un test qui ne
# tourne pas en CI ne vaut rien. Conséquence assumée et inscrite au tableau de couverture :
# os_prep `hostname` et `service: chronyd` ne sont pas idempotents ici (ils exigent systemd).
# Bascule vers ubi-init possible plus tard SI la CI cible autorise --privileged.
#
# Ansible n'est PAS installé dans l'image : la cible est pilotée DEPUIS le poste via
# containers.podman.podman — on teste ainsi aussi la couche de connexion, un endroit où les
# playbooks cassent. Seul python3 est requis (interpréteur des modules Ansible distants).

FROM registry.access.redhat.com/ubi9/ubi:latest

# Paquets minimaux réellement présents dans les repos UBI et utiles au harnais :
#   python3  : interpréteur des modules Ansible pilotés à distance
#   openssl  : lecture du certificat (preflight check_certificate, si joué en réel)
#   iproute  : fournit `ss` (post_checks : ports en écoute)
RUN dnf -y install --nodocs python3 openssl iproute \
    && dnf clean all

# On reste root : la cible réelle est root et les rôles posent des fichiers root (certs 0600).
# Fidélité à la cible, sans avoir besoin de --privileged.
USER root

# Garder le conteneur vivant pour que podman s'y connecte (pas de systemd en PID 1).
CMD ["sleep", "infinity"]
