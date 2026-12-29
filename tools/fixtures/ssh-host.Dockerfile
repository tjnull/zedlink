# Test only. Inject the disposable client's public key at runtime.
FROM fedora:latest
RUN dnf -y --setopt=install_weak_deps=False install openssh-server openssh-clients git-core libxkbcommon-x11 libX11-xcb libX11 shadow-utils \
      && dnf clean all \
      && useradd -m -s /bin/bash -p '*' tester \
      && install -d -m 0755 /run/sshd \
      && install -d -m 0700 -o tester -g tester ~tester/.ssh ~tester/workspace
COPY --chmod=755 <<'SH' /usr/local/bin/start-test-host
#!/bin/sh
set -eu
ssh-keygen -q -t ed25519 -N '' -f /run/test_host_key
exec /usr/sbin/sshd -D -e -f /dev/null -h /run/test_host_key \
    -o AllowUsers=tester -o AuthenticationMethods=publickey -o PasswordAuthentication=no \
    -o PermitRootLogin=no -o KbdInteractiveAuthentication=no -o DisableForwarding=yes \
    -o 'Subsystem=sftp internal-sftp'
SH
ENTRYPOINT ["/usr/local/bin/start-test-host"]
