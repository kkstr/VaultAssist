# Two throwaway Proxmox nodes and a throwaway Pi, for setup/test/qdevice.sh. Only for tests.
# The nodes have Proxmox's own corosync, its cluster file system and pvecm, but nothing that runs guests.
FROM debian:trixie AS base
RUN apt-get update -q \
 && DEBIAN_FRONTEND=noninteractive apt-get install -qy --no-install-recommends \
      systemd systemd-sysv dbus iproute2 procps python3 openssl ca-certificates curl \
 && rm -f /lib/systemd/system/multi-user.target.wants/getty.target
# Without this file, installing a package starts and stops its service, as on a real machine.
RUN rm -f /usr/sbin/policy-rc.d
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]

FROM base AS pi
RUN DEBIAN_FRONTEND=noninteractive apt-get install -qy --no-install-recommends sudo adduser libnss3 \
 && adduser --disabled-password --gecos '' krist

FROM base AS node
# The checksum is that of the key on a real node.
RUN curl -fsSo /usr/share/keyrings/proxmox-release-trixie.gpg \
      https://enterprise.proxmox.com/debian/proxmox-release-trixie.gpg \
 && echo '1bcd2d5bab556076c9ea756a84fe2b7445b13f4ef6e97b2e412b68778377ba6d  /usr/share/keyrings/proxmox-release-trixie.gpg' | sha256sum -c \
 && echo 'deb [signed-by=/usr/share/keyrings/proxmox-release-trixie.gpg] http://download.proxmox.com/debian/pve trixie pve-no-subscription' \
      > /etc/apt/sources.list.d/proxmox.list \
 && apt-get update -q \
 && DEBIAN_FRONTEND=noninteractive apt-get install -qy --no-install-recommends \
      openssh-server openssh-client corosync pve-cluster libpve-cluster-api-perl \
 && rm -f /etc/ssh/ssh_host_* \
 && dpkg-query -W corosync pve-cluster libpve-cluster-api-perl
