"""Disposable QEMU SSH fixture. Requires a local Debian-style kernel and OpenSSH."""
from contextlib import contextmanager
import lzma
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import time

from test_container_host import run_fixture, ssh_client


def initramfs(root, kernel):
    guest = root / "guest"
    for folder in ("etc", "proc", "sys", "dev", "tmp", "run/sshd", "bin", "root", "srv/tester/.ssh"):
        (guest / folder).mkdir(parents=True, exist_ok=True)
    for folder in guest.rglob("*"):
        folder.chmod(0o755)
    guest.chmod(0o755)
    (guest / "etc/passwd").write_text(
        "root:*:0:0:root:/root:/bin/sh\nsshd:*:74:74:sshd:/run/sshd:/bin/false\n"
        "tester:*:1000:1000:tester:/srv/tester:/bin/bash\n"
    )
    (guest / "etc/group").write_text("root:x:0:\nsshd:x:74:\ntester:x:1000:\n")
    (guest / "etc/hosts").write_text("127.0.0.1 localhost\n")
    for item in (guest / "etc").iterdir():
        item.chmod(0o644)
    binaries = [Path(shutil.which(name)) for name in ("busybox", "sshd", "scp", "bash", "gzip", "git")]
    binaries.extend(Path("/usr/lib/openssh").glob("sshd-*"))
    libs = set()
    for binary in [*binaries, root / "remote-server"]:
        listing = subprocess.run(["ldd", binary], capture_output=True, text=True)
        libs.update(Path(name) for name in re.findall(r"(/[^\s]+) \(0x", listing.stdout))
    for source in binaries + sorted(libs):
        path = guest / ("bin/" + source.name if source.name in ("busybox", "bash") else source.relative_to("/"))
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(source, path)
    for parent in guest.rglob("*"):
        if parent.is_dir():
            parent.chmod(0o755)
    version = kernel.name.removeprefix("vmlinuz-")
    driver = next((Path("/lib/modules") / version).rglob("e1000.ko*"))
    content = driver.read_bytes()
    (guest / "e1000.ko").write_bytes(lzma.decompress(content) if driver.suffix == ".xz" else content)
    for key in (root / "client", guest / "host"):
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "fixture", "-f", key], check=True)
    shutil.copy(root / "client.pub", guest / "srv/tester/.ssh/authorized_keys")
    init = guest / "init"
    init.write_text("""#!/bin/busybox sh
set -eu
export PATH=/bin:/usr/bin:/usr/sbin
/bin/busybox --install -s /bin
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mkdir -p /dev/pts /srv/tester/workspace
mount -t devpts devpts /dev/pts
chmod 1777 /tmp
echo disposable > /srv/tester/workspace/check.txt
chown -R 1000:1000 /srv/tester
insmod /e1000.ko
ip link set lo up
ip link set eth0 up
ip addr add 10.0.2.15/24 dev eth0
ip route add default via 10.0.2.2
sleep 2
ip address show eth0
exec /usr/sbin/sshd -D -e -f /dev/null -h /host -o AllowUsers=tester -o AuthenticationMethods=publickey -o PasswordAuthentication=no -o PermitRootLogin=no -o KbdInteractiveAuthentication=no -o DisableForwarding=yes -o 'Subsystem=sftp internal-sftp'
""")
    init.chmod(0o755)
    archive = root / "initrd"
    with archive.open("wb") as output:
        names = subprocess.check_output(["find", ".", "-print0"], cwd=guest)
        subprocess.run(["cpio", "--null", "-o", "-H", "newc", "--owner=0:0", "--quiet"],
                       cwd=guest, input=names, stdout=output, check=True)
    return archive


@contextmanager
def vm(root):
    kernel = Path(os.environ["ZEDLINK_TEST_KERNEL"])
    archive = initramfs(root, kernel)
    address = "127.0.0.1"
    with socket.socket() as sock:
        sock.bind((address, 0))
        port = sock.getsockname()[1]
    key = (root / "guest/host.pub").read_text()
    (root / "known_hosts").write_text(f"[{address}]:{port} {key}")
    remote = ssh_client(root, address, root / "client", port)
    # User-mode networking blocks outgoing connections. No host disks or shares.
    with (root / "console").open("wb") as console:
        guest = subprocess.Popen([
            "qemu-system-x86_64", "-no-user-config", "-nodefaults", "-display", "none",
            "-no-reboot", "-monitor", "none", "-serial", "stdio", "-accel", "tcg",
            "-cpu", "max", "-smp", "2", "-device", "virtio-rng-pci", "-m", "1024", "-kernel", kernel, "-initrd", archive,
            "-append", "console=ttyS0 quiet panic=1 net.ifnames=0",
            "-netdev", f"user,id=net,restrict=on,hostfwd=tcp:{address}:{port}-:22",
            "-device", "e1000,netdev=net",
        ], stdin=subprocess.DEVNULL, stdout=console, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 60
            while b"Server listening on" not in (root / "console").read_bytes():
                if guest.poll() is not None or time.monotonic() > deadline:
                    print((root / "console").read_text(errors="replace")[-600:])
                    raise RuntimeError("VM did not boot")
                time.sleep(.25)
            try:
                assert remote("cat workspace/check.txt") == "disposable"
            except subprocess.SubprocessError:
                print((root / "console").read_text(errors="replace")[-600:])
                raise
            print("PASS key-only SSH to disposable QEMU guest")
            yield f"{address}:{port}", remote
        finally:
            guest.terminate()
            try:
                guest.wait(5)
            except subprocess.TimeoutExpired:
                guest.kill()
                guest.wait()


if __name__ == "__main__":
    run_fixture(vm, "ssh-vm")
