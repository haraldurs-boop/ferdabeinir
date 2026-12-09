#!/bin/sh
# undo the last v2-install on the phone
exec ssh -i "$(dirname "$0")"/keys/u2_ed25519 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@172.16.42.1 "sh /var/backups/ferdabeinir-pre-v2/20261208-083741/rollback.sh"
