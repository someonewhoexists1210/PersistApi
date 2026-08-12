# One-shot downloader for the Syzygy tablebases.
#
# Fills the syzygy_data volume at /syzygy (wdl/ + dtz/) and exits. The app
# container mounts the same volume read-only, so the tablebases never touch
# the host filesystem or the app image.

FROM alpine:3.22

RUN apk add --no-cache bash curl ca-certificates

WORKDIR /opt/syzygy

COPY download.sh checksums.md5 ./

RUN chmod +x download.sh

VOLUME /syzygy

ENTRYPOINT ["bash", "/opt/syzygy/download.sh", "/syzygy"]
