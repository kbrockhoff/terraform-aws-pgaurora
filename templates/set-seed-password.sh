#!/bin/sh
# Sets a password user's seed password on its database role, so the multi-user rotation function
# can log in with the AWSCURRENT credentials before it rotates them (its confused-deputy check).
#
# Only a SCRAM-SHA-256 verifier computed here is sent to the database; the plaintext never leaves
# this process. The verifier format is the one PostgreSQL stores in pg_authid, which ALTER ROLE
# accepts as is.
#
# Inputs (environment):
#   CLUSTER_ARN, SECRET_ARN, DATABASE, REGION  as for run-setup.sh
#   ROLE_NAME      database role to set the password on
#   SEED_PASSWORD  the seed password written to the user's secret in the same run
#
# Requires python3 and AWS CLI v2.
set -eu

: "${ROLE_NAME:?}" "${SEED_PASSWORD:?}"

verifier=$(python3 -I -c '
import base64, hashlib, hmac, os
password = os.environ["SEED_PASSWORD"].encode()
salt = os.urandom(16)
iterations = 4096
salted = hashlib.pbkdf2_hmac("sha256", password, salt, iterations)
client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
stored_key = hashlib.sha256(client_key).digest()
server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
b64 = lambda b: base64.b64encode(b).decode()
print("SCRAM-SHA-256$%d:%s$%s:%s" % (iterations, b64(salt), b64(stored_key), b64(server_key)))
')
unset SEED_PASSWORD

sql="ALTER ROLE \"${ROLE_NAME}\" PASSWORD '${verifier}';"
STATEMENTS=$(printf '%s' "$sql" | base64 | tr -d '\n')
export STATEMENTS

sh "$(dirname "$0")/run-setup.sh"
