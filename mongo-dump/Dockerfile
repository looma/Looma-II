# The MongoDB series is a build argument because not every CPU can run 5.0:
# on arm64 it needs ARMv8.2-A and dies with "Illegal instruction" on older cores
# (Cortex-A53/A72/A73: ODROID-N2, Raspberry Pi 4). The installers pick
# mongo:4.4.29-focal there (LOOMA_MONGO_IMAGE in docker-compose.yml); Looma only
# needs 4.2+. Both tags are multi-arch (amd64 + arm64).
ARG MONGO_IMAGE=mongo:5.0.27-focal
FROM ${MONGO_IMAGE}

COPY ./dump/ /dump
COPY mongorestore.sh /docker-entrypoint-initdb.d/mongorestore.sh
