#!/bin/sh
# Run only inside the disposable Debian build root.
set -eu
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
echo "127.0.0.1 localhost" >/etc/hosts
echo "::1 localhost ip6-localhost" >>/etc/hosts
# Reserve room for the package indexes up front. The emulator cannot
# relocate a growing anonymous mmap if another mapping follows it.
cat >/etc/apt/apt.conf.d/99saush <<'EOF'
APT::Cache-Start "67108864";
Acquire::Languages "none";
EOF
dpkg -i /opt/debs/*.deb
dpkg --audit >/tmp/audit
cat /tmp/audit
test ! -s /tmp/audit
test -s /etc/ssl/certs/ca-certificates.crt
test "$(dpkg --print-architecture)" = arm64
for cmd in ssh scp sftp ssh-keygen git curl tini bash; do command -v "$cmd"; done
# Use a real child reaper without booting systemd in the emulator.
cat >/usr/sbin/init <<'EOF'
#!/bin/sh
exec /usr/bin/tini -- /bin/sleep infinity
EOF
cat >/usr/local/bin/saush-login <<'EOF'
#!/bin/sh
export HOME=/root USER=root LOGNAME=root SHELL=/bin/bash
cd "$HOME" || exit 1
cat /etc/motd
exec /bin/bash -il
EOF
chmod 755 /usr/sbin/init /usr/local/bin/saush-login
printf 'Welcome to Saush!\n\nDebian GNU/Linux %s (arm64)\n\n' "$(cat /etc/debian_version)" >/etc/motd
rm -rf /opt/debs /tmp/audit /var/log/apt/* /var/log/dpkg.log /var/log/alternatives.log
rm -f /etc/apt/apt.conf.d/docker-clean /etc/machine-id /etc/resolv.conf
: >/etc/machine-id
