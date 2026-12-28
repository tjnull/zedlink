#!/usr/bin/env python3
"""Signed desktop bundles and opt-in update checks. No network publishing."""
import argparse
import hashlib
import json
import mmap
import os
from pathlib import Path
import platform
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PLATFORM = f"{platform.system().lower()}-{platform.machine().lower()}"
EXE = ".exe" if os.name == "nt" else ""
BINARIES = {"editor": "zed-source/target/debug/zed"+EXE, "gateway":"gateway/target/debug/zedlink-gateway"+EXE}
LIMIT = 4 * 1024**3
SUPPORT = ["deploy/cloudflare-worker/worker.mjs", "deploy/cloudflare-worker/wrangler.jsonc",
           "deploy/cloudflare-worker/README.md", "LICENSE", "gateway/web/icons/icon-512.png",
           "tools/desktop_release.py", "tools/desktop_host.py", "tools/desktop_tray.py",
           "tools/zedlink_manager.py", "tools/zedlink_probe_client.py",
           "tools/launch_patched_zed.py", "tools/pair_phone.py", "tools/zed_task_installer.py"]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def signature(key, manifest, sig, verify=False):
    if not verify and os.name != "nt":
        require(not key.is_symlink() and not key.stat().st_mode & 0o077, "Signing key must be private")
    operation = ["-verify", "-pubin", "-sigfile", str(sig)] if verify else ["-sign", "-out", str(sig)]
    result = subprocess.run(["openssl","pkeyutl","-rawin","-inkey",str(key),"-in",str(manifest),*operation],
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    require(result.returncode == 0, "Signature check or signing failed")


def build(destination, serial, key, editor, gateway):
    require(0 < serial < 2**63, "Use an increasing positive release number")
    require(not key.resolve().is_relative_to(ROOT), "Store the signing key outside the checkout")
    require(editor.is_file() and not editor.is_symlink() and editor.stat().st_size > 0,
            "Expected a nonempty editor binary")
    # Zed 1.33's filesystem asset loader panics outside a checkout. Even
    # --help succeeds on this build, so catch the known loader before signing.
    with editor.open("rb") as source, mmap.mmap(source.fileno(), 0, access=mmap.ACCESS_READ) as binary:
        require(binary.find(b"dev asset loading requires running from within the checkout") == -1,
                "This editor requires a Zed checkout. Build a release editor or use --features util/debug-embed.")
    destination.mkdir(parents=True,exist_ok=True)
    files = {BINARIES["editor"]:editor, BINARIES["gateway"]:gateway}
    support = SUPPORT.copy()
    if (ROOT/"tools/connection_support.py").is_file():
        support.append("tools/connection_support.py")
    if os.name == "nt":
        support = ["LICENSE","tools/Start-ZedLinkNative.ps1"]
    for name in ("zed-source/LICENSE-GPL", "zed-source/LICENSE-APACHE"):
        if (ROOT/name).is_file():
            support.append(name)
    files.update({name:ROOT/name for name in support})
    size = sum(p.stat().st_size for p in files.values())
    require(0 < size < LIMIT, "Invalid bundle size")
    with tempfile.TemporaryDirectory(dir=destination) as temp:
        stage = Path(temp)
        package = stage/f"{serial}.zip"
        with zipfile.ZipFile(package,"x",compression=zipfile.ZIP_DEFLATED,compresslevel=1) as archive:
            for name, path in files.items():
                require(path.is_file() and not path.is_symlink(), "Expected a regular file")
                archive.write(path, name)
        manifest = stage/"latest.json"
        manifest.write_text(json.dumps(dict(serial=serial,platform=PLATFORM,sha256=digest(package),
                                            bytes=package.stat().st_size),sort_keys=True))
        signature(key,manifest,stage/"latest.sig")
        require(not (destination/package.name).exists(),"Serial already published locally")
        for name in (package.name,"latest.sig","latest.json"):
            (stage/name).replace(destination/name)


class RefuseRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args):
        return None


def fetch(feed, name, stage, limit):
    url = urllib.parse.urlsplit(feed)
    if url.scheme == "https":
        require(url.hostname and not url.username and not url.password and not url.query and not url.fragment,
                "Expected a credential-free HTTPS feed")
        opener = urllib.request.build_opener(RefuseRedirect, urllib.request.ProxyHandler({}),
            urllib.request.HTTPSHandler(context=ssl.create_default_context()))
        source = opener.open(feed.rstrip("/")+"/"+name,timeout=45)
    else:
        require(Path(feed).is_absolute(), "Use HTTPS or an absolute local feed directory")
        source = (Path(feed)/name).open("rb")
    with source, (stage/name).open("xb") as file:
        while block := source.read(1024**2):
            limit -= len(block)
            require(limit >= 0, "Oversized release file")
            file.write(block)
    return stage/name


def install(destination,feed,key):
    destination.mkdir(mode=0o700,parents=True,exist_ok=True)
    require(not destination.is_symlink() and (os.name=="nt" or
        (destination.stat().st_uid==os.getuid() and not destination.stat().st_mode & 0o077)),
        "Use a private installation directory")
    with (destination/"update.lock").open("a+b") as lock:
        if os.name=="nt":
            import msvcrt
            msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        else:
            import fcntl
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        with tempfile.TemporaryDirectory(dir=destination) as temp:
            stage=Path(temp)
            manifest=fetch(feed,"latest.json",stage,4096)
            signature(key,manifest,fetch(feed,"latest.sig",stage,1024),True)
            data=json.loads(manifest.read_bytes())
            serial=data["serial"]
            require(data["platform"]==PLATFORM and type(serial) is int and 0 < serial < 2**63,
                    "Wrong platform or release")
            current=destination/"current.json"
            previous=json.loads(current.read_text()) if current.exists() else {"serial":0}
            require(serial>=previous["serial"], "Refusing downgrade")
            if serial==previous["serial"]:
                require(previous==data,"Conflicting release serial")
                return False
            size=data["bytes"]
            require(type(size) is int and 0<size<LIMIT,"Invalid archive size")
            package=fetch(feed,f"{serial}.zip",stage,size)
            require(package.stat().st_size==size and digest(package)==data["sha256"], "Invalid archive digest")
            payload=stage/"payload"
            payload.mkdir()
            with zipfile.ZipFile(package) as archive:
                names=archive.namelist()
                allowed=set(BINARIES.values())|set(SUPPORT)|{"tools/connection_support.py","tools/Start-ZedLinkNative.ps1",
                                                          "zed-source/LICENSE-GPL","zed-source/LICENSE-APACHE"}
                require(len(set(names))==len(names) and set(BINARIES.values())<=set(names)<=allowed,"Unexpected bundle contents")
                require(sum(entry.file_size for entry in archive.infolist())<=LIMIT, "Oversized archive")
                for name in names:
                    output=payload/name
                    output.parent.mkdir(parents=True,exist_ok=True)
                    with archive.open(name) as reader, output.open("xb") as writer:
                        shutil.copyfileobj(reader,writer,1024**2)
                    output.chmod(0o700 if name in BINARIES.values() else 0o600)
            target = destination/str(serial)
            if target.exists():
                # An interrupted activation may have left a staged directory.
                # Only reuse it if every installed file matches this signed payload.
                require(target.is_dir() and not target.is_symlink(), "Conflicting version directory")
                existing = list(target.rglob("*"))
                require(not any(p.is_symlink() for p in existing) and
                        {p.relative_to(target).as_posix() for p in existing if not p.is_dir()} == set(names)
                        and all((target/name).is_file() and digest(target/name) == digest(payload/name)
                                for name in names), "Conflicting version contents")
            else:
                payload.rename(target)
            manifest.replace(current)
            return True


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    commands=parser.add_subparsers(dest="action",required=True)
    package=commands.add_parser("build")
    package.add_argument("output",type=Path)
    package.add_argument("serial",type=int)
    package.add_argument("key",type=Path)
    for name,path in BINARIES.items():
        package.add_argument("--"+name,type=Path,default=ROOT/path)
    for name in ["install","watch"]:
        command=commands.add_parser(name)
        command.add_argument("destination",type=Path)
        command.add_argument("feed")
        command.add_argument("public_key",type=Path)
    run=commands.add_parser("run")
    run.add_argument("destination",type=Path)
    run.add_argument("component",choices=["editor","host","gateway","manager"])
    run.add_argument("args",nargs=argparse.REMAINDER)
    args=parser.parse_args()
    if args.action=="build":
        build(args.output,args.serial,args.key,args.editor,args.gateway)
    elif args.action=="run":
        serial=json.loads((args.destination/"current.json").read_text())["serial"]
        require(type(serial) is int and serial>0,"Invalid installed release")
        version=args.destination.resolve()/str(serial)
        if args.component in BINARIES:
            command=[str(version/BINARIES[args.component])]
            if args.component == "editor":
                os.environ["ZEDLINK_DESKTOP"] = "1"
        else:
            command=[sys.executable,str(version/"tools"/("desktop_host.py" if args.component=="host" else "zedlink_manager.py"))]
        os.execv(command[0],command+args.args)
    else:
        while True:
            try:
                changed=install(args.destination,args.feed,args.public_key)
                print("Updated for next launch" if changed else "Current", flush=True)
            except (ValueError, OSError, zipfile.BadZipFile, KeyError):
                if args.action!="watch": raise
                print("Update failed. Installed version retained.",file=sys.stderr)
            if args.action!="watch": return
            time.sleep(6*3600)


if __name__=="__main__":
    main()
