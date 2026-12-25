# Stdio-to-HTTP MCP bridge for ESP-KVM's native POST /mcp endpoint (v0.98+).
# Reads the blade's Bearer token from 1Password on first request so no token
# ever lands in MCP client config files or logs.
# Wrapped by `nix run .#kvm-mcp`; @-placeholders are filled in by flake.nix.
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

with open("@fleetFile@", encoding="utf-8") as _f:
    FLEET = json.load(_f)
DEFAULT_TOKEN_PREFIX = "op://private/espkvm-mcp-tokens"
DEFAULT_SA_TOKEN_FILE = os.path.expanduser("~/.config/nixlab/op-private-token")


def load_token(host: str) -> str:
    env_tok = os.environ.get("ESPKVM_TOKEN")
    if env_tok:
        return env_tok.strip()
    ref = os.environ.get("ESPKVM_TOKEN_REF") or f"{DEFAULT_TOKEN_PREFIX}/{host}"
    env = os.environ.copy()
    if "OP_SERVICE_ACCOUNT_TOKEN" not in env and os.path.isfile(DEFAULT_SA_TOKEN_FILE):
        with open(DEFAULT_SA_TOKEN_FILE, encoding="utf-8") as f:
            sa = f.read().strip()
        if sa:
            env["OP_SERVICE_ACCOUNT_TOKEN"] = sa
    return subprocess.check_output(["op", "read", ref], text=True, env=env).strip()


def jsonrpc_error(msg_id, code: int, message: str) -> str:
    return json.dumps(
        {
            "jsonrpc": "2.0",
            "id": msg_id,
            "error": {"code": code, "message": message},
        },
        separators=(",", ":"),
    )


def main() -> int:
    if len(sys.argv) != 2 or sys.argv[1] in ("-h", "--help"):
        print(
            f"usage: kvm-mcp <host>\nhosts: {', '.join(sorted(FLEET.keys()))}",
            file=sys.stderr,
        )
        return 2

    host = sys.argv[1]
    if host not in FLEET:
        print(f"unknown KVM host: {host}", file=sys.stderr)
        return 2

    mcp_url = FLEET[host]["mcpUrl"]
    token: str | None = None

    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as exc:
            sys.stdout.write(jsonrpc_error(None, -32700, f"invalid JSON: {exc}") + "\n")
            sys.stdout.flush()
            continue

        msg_id = msg.get("id")
        is_notification = "id" not in msg

        try:
            if token is None:
                token = load_token(host)
            req = urllib.request.Request(
                mcp_url,
                data=line.encode("utf-8"),
                headers={
                    "Authorization": f"Bearer {token}",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=130) as resp:
                body = resp.read().decode("utf-8").strip()
                if resp.status != 202 and body:
                    # Emit compact single-line JSON for stdio MCP framing.
                    parsed = json.loads(body)
                    sys.stdout.write(json.dumps(parsed, separators=(",", ":")) + "\n")
                    sys.stdout.flush()
        except urllib.error.HTTPError as exc:
            err_body = exc.read().decode("utf-8", errors="replace").strip()
            if not is_notification:
                sys.stdout.write(
                    jsonrpc_error(msg_id, -32000, f"HTTP {exc.code}: {err_body}") + "\n"
                )
                sys.stdout.flush()
        except Exception as exc:
            if not is_notification:
                sys.stdout.write(jsonrpc_error(msg_id, -32000, str(exc)) + "\n")
                sys.stdout.flush()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
