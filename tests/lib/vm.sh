#!/usr/bin/env bash
# Sourcé par les suites qui jouent le preflight complet : fait du conteneur une « VM
# conforme » pour les contrôles système.
#   VM_FACTS        -e JSON : faits d'une VM Satellite conforme (RAM, CPU, swap, OS,
#                   montages, dont /var/lib/pulp et /var/lib/pgsql dédiés en XFS pour
#                   check_mounts). Les tests passent leurs surcharges APRÈS (le dernier -e gagne).
#   trust_test_root installe la racine de la PKI de test dans le magasin du conteneur
#   untrust_test_root la retire (cas négatif)
# Le reste est réel : hostname/hostname -f, A/PTR/alias (--hostname, --add-host de
# tests/run_in_container.sh), locale (LANG=C.UTF-8), getent.
GIB=1073741824
VM_FACTS="$(python3 -c "
import json; G=${GIB}
print(json.dumps({
  'ansible_memtotal_mb': 20480, 'ansible_processor_vcpus': 4, 'ansible_swaptotal_mb': 4095,
  'ansible_distribution_major_version': '9', 'ansible_architecture': 'x86_64',
  'ansible_mounts': [
    {'mount': '/', 'device': '/dev/mapper/rhel-root', 'fstype': 'xfs', 'options': 'rw,relatime',
     'size_total': 60*G, 'size_available': 40*G},
    {'mount': '/var', 'device': '/dev/mapper/rhel-var', 'fstype': 'xfs', 'options': 'rw,relatime',
     'size_total': 20*G, 'size_available': 15*G},
    {'mount': '/tmp', 'device': '/dev/mapper/rhel-tmp', 'fstype': 'xfs', 'options': 'rw,nosuid,nodev',
     'size_total': 5*G, 'size_available': 4*G},
    {'mount': '/var/lib/pulp', 'device': '/dev/mapper/vg_satellite-pulp', 'fstype': 'xfs',
     'options': 'rw,relatime', 'size_total': 300*G, 'size_available': 299*G},
    {'mount': '/var/lib/pgsql', 'device': '/dev/mapper/vg_satellite-pgsql', 'fstype': 'xfs',
     'options': 'rw,relatime', 'size_total': 50*G, 'size_available': 49*G}]}))")"
export VM_FACTS

trust_test_root() {
  cp tests/certs/pki/root.crt /etc/pki/ca-trust/source/anchors/satellite-test-root.crt
  update-ca-trust
}
untrust_test_root() {
  rm -f /etc/pki/ca-trust/source/anchors/satellite-test-root.crt
  update-ca-trust
}
