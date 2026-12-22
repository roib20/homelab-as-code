#!/bin/sh
set -eu

bun /app/node_modules/prisma/build/index.js migrate deploy
bun /app/scripts/migrate-config.js
bun /app/scripts/hash-file-passwords.js
