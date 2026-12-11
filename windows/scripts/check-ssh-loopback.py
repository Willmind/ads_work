#!/usr/bin/env python3
"""Exercise production SSH.NET against loopback-only SSH + a temporary real Git repo.

Requires test-only paramiko. Usage: python check-ssh-loopback.py <dotnet> <Checks.dll>
No real account, private key, Jumpserver or external Git remote is used.
"""
import os
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import paramiko


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: check-ssh-loopback.py <dotnet> <Checks.dll>")
    dotnet, checks = map(lambda value: str(Path(value).resolve()), sys.argv[1:])
    with tempfile.TemporaryDirectory(prefix="adswork-ssh-loopback-") as temporary:
        root = Path(temporary)
        env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                   GIT_AUTHOR_NAME="Offline Fixture", GIT_AUTHOR_EMAIL="fixture@example.invalid",
                   GIT_COMMITTER_NAME="Offline Fixture", GIT_COMMITTER_EMAIL="fixture@example.invalid")

        def git(*args, cwd=root):
            return subprocess.check_output(["/usr/bin/git", *args], cwd=cwd, env=env,
                                           stderr=subprocess.DEVNULL, text=True).strip()

        git("init", "--bare", "--quiet", "origin.git")
        git("init", "--quiet", "-b", "main", "repo")
        repo = root / "repo"
        git("commit", "--allow-empty", "-m", "offline fixture", cwd=repo)
        git("branch", "feature/login", cwd=repo)
        git("branch", "origin/nested", cwd=repo)
        git("remote", "add", "origin", str(root / "origin.git"), cwd=repo)
        git("push", "--all", "origin", cwd=repo)
        git("fetch", "--prune", "origin", cwd=repo)
        commit = git("rev-parse", "--short", "HEAD", cwd=repo)
        env["MWD_FIXTURE_REPO"] = str(repo)

        client_key = paramiko.RSAKey.generate(2048)
        host_key = paramiko.RSAKey.generate(2048)
        key_path = root / "fixture-key.pem"
        client_key.write_private_key_file(str(key_path))
        key_path.chmod(0o600)
        commands = []
        errors = []
        transports = []
        workers = []
        stop = threading.Event()

        class Fixture(paramiko.ServerInterface):
            def __init__(self):
                self.shell = threading.Event()

            def get_allowed_auths(self, username):
                return "publickey"

            def check_auth_publickey(self, username, key):
                return paramiko.AUTH_SUCCESSFUL if username == "fixture" and key == client_key else paramiko.AUTH_FAILED

            def check_channel_request(self, kind, chanid):
                return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

            def check_channel_pty_request(self, *args):
                return True

            def check_channel_shell_request(self, channel):
                self.shell.set()
                return True

        def serve(connection):
            transport = paramiko.Transport(connection)
            transports.append(transport)
            try:
                transport.add_server_key(host_key)
                fixture = Fixture()
                transport.start_server(server=fixture)
                channel = transport.accept(10)
                if channel is None or not fixture.shell.wait(10):
                    raise RuntimeError("SSH fixture did not receive a PTY shell")
                channel.sendall("private-user@private-host 离线测试横幅\r\nMenu 1> ".encode())
                pending = b""
                step = 0
                while not stop.is_set():
                    data = channel.recv(32768)
                    if not data:
                        break
                    pending += data
                    while b"\r" in pending:
                        raw, pending = pending.split(b"\r", 1)
                        command = raw.decode("utf-8")
                        if step < 2:
                            if command != "1":
                                raise RuntimeError("Unexpected menu choice")
                            step += 1
                            channel.sendall(b"\r\nMenu 2> " if step == 1 else b"\r\nprivate-user@private-host$ ")
                            continue
                        if command == "exit":
                            return
                        commands.append(command)
                        if command.startswith("stty -echo; printf "):
                            command = command.removeprefix("stty -echo; ")
                        elif not re.search(r"__MWD_[0-9a-f]{32}_BEGIN__", command):
                            raise RuntimeError("Unexpected non-framed command")
                        # Only this fixture's synthetic key authenticates. Map the one remote path
                        # to our temporary repo; sudo is a function, never the real system binary.
                        prelude = """
cd() {
  if [ "$#" = 2 ] && [ "$1" = '--' ] && [ "$2" = '/path/to/project' ]; then
    command cd "$MWD_FIXTURE_REPO"
  else return 125; fi
}
sudo() {
  if [ "$1" != '-n' ] || [ "$2" != 'git' ]; then return 126; fi
  shift 2
  command /usr/bin/git "$@"
}
"""
                        result = subprocess.run(["/bin/sh", "-c", prelude + command], cwd=root,
                                                env=env, capture_output=True, timeout=15)
                        if result.returncode != 0:
                            raise RuntimeError("Production shell framing failed in fixture")
                        channel.sendall(result.stdout + result.stderr + b"private-user@private-host$ ")
            except (EOFError, ConnectionResetError):
                pass
            except Exception as error:
                errors.append(str(error))
            finally:
                transport.close()

        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen(8)
            listener.settimeout(0.2)
            port = listener.getsockname()[1]

            def accept():
                while not stop.is_set():
                    try:
                        connection, _ = listener.accept()
                    except socket.timeout:
                        continue
                    except OSError:
                        break
                    worker = threading.Thread(target=serve, args=(connection,), daemon=True)
                    workers.append(worker)
                    worker.start()

            thread = threading.Thread(target=accept, daemon=True)
            thread.start()
            try:
                result = subprocess.run([dotnet, checks, "--ssh-loopback", str(port), str(key_path),
                                         str(root / "client-data"), commit], env=env, timeout=150)
            finally:
                stop.set()
                for transport in transports:
                    transport.close()
                thread.join(2)
                for worker in workers:
                    worker.join(2)
            if result.returncode:
                raise SystemExit(result.returncode)
            if errors:
                raise RuntimeError("; ".join(errors))
            if sum("git fetch --prune origin" in command for command in commands) != 2:
                raise RuntimeError("Only syncBranches and deploy may fetch")
            if sum("git pull --ff-only origin" in command for command in commands) != 1:
                raise RuntimeError("Only deploy may pull")
            print("PASS production SSH.NET + PTY + two menus + shell frames + isolated real Git")


if __name__ == "__main__":
    main()
