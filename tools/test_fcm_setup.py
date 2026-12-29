"""Exercise local Firebase credential parsing and JWT signing without contacting Google."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

GATEWAY = Path(__file__).resolve().parents[1]/"gateway/target/debug/zedlink-gateway"


def check(gateway=GATEWAY):
    env = {k: v for k, v in os.environ.items() if not k.startswith("ZEDLINK_")}
    with tempfile.TemporaryDirectory() as directory:
        state = Path(directory)
        account = state / "fcm-account.json"
        def attempt(success):
            result = subprocess.run([gateway, "check-fcm", state], env=env, capture_output=True)
            assert (result.returncode == 0) == success
            assert b"PRIVATE KEY" not in result.stdout + result.stderr
        attempt(False)
        private = subprocess.check_output(["openssl", "genpkey", "-algorithm", "RSA",
            "-pkeyopt", "rsa_keygen_bits:2048"], stderr=subprocess.DEVNULL).decode()
        account.touch(mode=0o600)
        account.write_text(json.dumps(dict(project_id="test-project", client_email="test@example.invalid",
                                           private_key=private)))
        attempt(True)
        if os.name != "nt":
            account.chmod(0o644)
            attempt(False)
            account.chmod(0o600)
            account.rename(state / "other")
            account.symlink_to(state / "other")
            attempt(False)
            env["ZEDLINK_FCM_ACCOUNT_FILE"] = str(state / "other")
            attempt(True)
        print("PASS Firebase local signing and credential restrictions")


if __name__ == "__main__":
    check()
