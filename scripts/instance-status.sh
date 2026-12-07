#!/bin/sh
# Report the state of the LLM instance, run as root on the instance by `make status`.
# Like close-volume.sh, devices are discovered (dmsetup, findmnt) instead of reading the
# ansible/group_vars values: they stay the single source of truth.

echo "hostname: $(hostname)"
echo "uptime  : $(uptime)"

if command -v nvidia-smi >/dev/null 2>&1; then
  nvidia-smi --query-gpu=index,name,memory.used,memory.total,utilization.gpu \
    --format=csv,noheader | sed 's/^/gpu     : /'
else
  echo "gpu     : nvidia-smi not found (driver not installed?)"
fi

names="$(dmsetup ls --target crypt | awk '$1 != "No" { print $1 }')"
if [ -z "${names}" ]; then
  echo "volume  : no open LUKS device (the instance was rebooted?)"
  echo "          run 'make ansible-run' to unlock it and start Docker"
else
  for name in ${names}; do
    target="$(findmnt --source "/dev/mapper/${name}" --noheadings --output TARGET || true)"
    if [ -n "${target}" ]; then
      echo "volume  : /dev/mapper/${name} mounted on ${target}"
      df -h "${target}" | sed -n '2s/^/          /p'
    else
      echo "volume  : /dev/mapper/${name} open but not mounted"
    fi
  done
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "docker  : not installed (instance not provisioned?)"
elif systemctl is-active --quiet docker; then
  containers="$(docker ps -a --format '{{.Names}} : {{.Status}}')"
  if [ -n "${containers}" ]; then
    echo "${containers}" | sed 's/^/docker  : /'
  else
    echo "docker  : running, no containers"
  fi
else
  echo "docker  : not running (volume locked? run 'make ansible-run')"
fi
