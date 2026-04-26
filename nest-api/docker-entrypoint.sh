#!/bin/sh
set -e
echo "Syncing Prisma schema to database..."
npx prisma db push --accept-data-loss
echo "Starting NestJS application..."
node dist/main.js
