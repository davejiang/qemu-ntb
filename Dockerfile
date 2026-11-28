# Two VMs on a virtual NTB, ready to run: the prebuilt bundle on Ubuntu.
#   docker run --rm -it --device /dev/kvm ghcr.io/oguzhankynk/qemu-ntb
# Without --device /dev/kvm the VMs run under TCG (slower, still fine).
# Built by .github/workflows/release.yml from out/<bundle>.tar.xz.
FROM ubuntu:22.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        libglib2.0-0 libpixman-1-0 libslirp0 libpng16-16 libjpeg-turbo8 tmux xz-utils && \
    rm -rf /var/lib/apt/lists/*
WORKDIR /qemu-ntb
COPY scripts scripts
COPY demo demo
COPY tests tests
COPY LICENSING.md LICENSE-GPL-2.0 LICENSE-MIT README.md ./
ARG BUNDLE
COPY out/${BUNDLE} /tmp/bundle.tar.xz
RUN scripts/get-prebuilt.sh --file /tmp/bundle.tar.xz && rm /tmp/bundle.tar.xz
ENV TERM=xterm-256color
CMD ["scripts/demo.sh"]
