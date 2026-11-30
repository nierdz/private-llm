#!/bin/sh
# Run as root on the instance by `make destroy`, before the instance is deleted: stops Docker
# (its data-root is on the volume), unmounts the encrypted volume and closes LUKS, so ext4 does
# not replay its journal on the next mount and nothing is lost in flight.
# Mapping names are discovered (the only dm-crypt device is the data volume), so the values in
# ansible/group_vars stay the single source of truth.
set -eu

systemctl stop docker.socket docker.service

names="$(dmsetup ls --target crypt | awk '$1 != "No" { print $1 }')"
if [ -z "${names}" ]; then
  echo "No open encrypted volume"
  exit 0
fi

for name in ${names}; do
  if findmnt --source "/dev/mapper/${name}" >/dev/null; then
    umount "/dev/mapper/${name}"
  fi
  cryptsetup close "${name}"
  echo "Closed /dev/mapper/${name}"
done
