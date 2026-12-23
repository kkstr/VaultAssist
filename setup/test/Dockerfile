# The Pi's own network software, for setup/test/own-dns.sh. Only for GitHub Actions.
FROM debian:trixie
RUN echo 'deb [trusted=yes] http://archive.raspberrypi.com/debian trixie main' > /etc/apt/sources.list.d/raspi.list \
 && apt-get update -q \
 && DEBIAN_FRONTEND=noninteractive apt-get install -qy --no-install-recommends \
      systemd systemd-sysv dbus udev iproute2 procps network-manager netplan.io dnsmasq-base \
 && rm -f /usr/lib/udev/rules.d/85-nm-unmanaged.rules \
 && dpkg-query -W network-manager libnetplan1
CMD ["/sbin/init"]
