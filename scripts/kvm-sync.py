# Reconcile declarative ESP-KVM settings (services/kvm.nix) across the fleet
# and optionally mint scoped /mcp agent tokens directly into 1Password.
# Wrapped by `nix run .#kvm-sync`; @-placeholders are filled in by flake.nix.
import argparse
import http.cookiejar
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

with open("@fleetFile@", encoding="utf-8") as _f:
    _CONFIG = json.load(_f)
FLEET = _CONFIG["fleet"]
TOKEN_SCOPES = _CONFIG["tokenScopes"]

DEFAULT_LOGIN_ITEM = "op://private/espkvm"
DEFAULT_TOKEN_VAULT = "private"
DEFAULT_TOKEN_ITEM = "espkvm-mcp-tokens"


def op_read(ref: str) -> str:
    return subprocess.check_output(["op", "read", ref], text=True).strip()


def kvm_login(base_url: str, user: str, password: str) -> urllib.request.OpenerDirector:
    cj = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
    body = json.dumps({"user": user, "password": password}).encode()
    req = urllib.request.Request(
        f"{base_url}/api/v1/auth/login",
        data=body,
        headers={"Content-Type": "application/json", "Origin": base_url},
        method="POST",
    )
    with opener.open(req, timeout=10) as resp:
        resp.read()
    return opener


def api_json(
    opener: urllib.request.OpenerDirector,
    base_url: str,
    path: str,
    method: str = "GET",
    payload: dict | None = None,
) -> dict:
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {"Origin": base_url}
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(
        f"{base_url}{path}",
        data=data,
        headers=headers,
        method=method,
    )
    with opener.open(req, timeout=10) as resp:
        return json.loads(resp.read().decode())


def save_tokens_to_1password(vault: str, title: str, new_tokens: dict[str, str]) -> None:
    """Persist minted tokens in a 1Password item via a 0600 shm template file."""
    if not new_tokens:
        return

    existing_id = None
    existing_doc = None
    probe = subprocess.run(
        ["op", "item", "get", title, "--vault", vault, "--format=json"],
        capture_output=True,
        text=True,
    )
    if probe.returncode == 0:
        existing_doc = json.loads(probe.stdout)
        existing_id = existing_doc["id"]

    if existing_doc is not None:
        fields = list(existing_doc.get("fields", []))
        by_label = {f.get("label"): f for f in fields if f.get("label")}
        for host, token in sorted(new_tokens.items()):
            if host in by_label:
                by_label[host]["value"] = token
            else:
                fields.append(
                    {
                        "id": host,
                        "type": "CONCEALED",
                        "label": host,
                        "value": token,
                    }
                )
        existing_doc["fields"] = fields
        template = existing_doc
    else:
        template = {
            "title": title,
            "category": "API_CREDENTIAL",
            "fields": [
                {
                    "id": host,
                    "type": "CONCEALED",
                    "label": host,
                    "value": token,
                }
                for host, token in sorted(new_tokens.items())
            ],
        }

    shm = os.environ.get("XDG_RUNTIME_DIR") or "/dev/shm"
    fd, path = tempfile.mkstemp(prefix="kvm-sync-", suffix=".json", dir=shm)
    try:
        os.chmod(path, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(template, f)
        if existing_id:
            cmd = ["op", "item", "edit", existing_id, "--vault", vault, "--template", path]
        else:
            cmd = ["op", "item", "create", "--vault", vault, "--template", path]
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
    finally:
        if os.path.exists(path):
            os.unlink(path)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Audit and sync declarative ESP-KVM settings and /mcp tokens."
    )
    parser.add_argument(
        "hosts",
        nargs="*",
        help="Subset of KVM hosts to target (default: all hosts in topology).",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Push drifted settings to each blade via PUT /api/v1/settings.",
    )
    parser.add_argument(
        "--mint-tokens",
        action="store_true",
        help="Mint missing or underscoped /mcp agent tokens into 1Password.",
    )
    parser.add_argument(
        "--rotate-tokens",
        action="store_true",
        help="Force-rotate /mcp agent tokens on every targeted blade.",
    )
    parser.add_argument(
        "--login-item",
        default=os.environ.get("ESPKVM_LOGIN_ITEM", DEFAULT_LOGIN_ITEM),
        help=f"1Password item prefix for username/password (default: {DEFAULT_LOGIN_ITEM}).",
    )
    parser.add_argument(
        "--token-vault",
        default=os.environ.get("ESPKVM_TOKEN_VAULT", DEFAULT_TOKEN_VAULT),
        help=f"1Password vault for minted MCP tokens (default: {DEFAULT_TOKEN_VAULT}).",
    )
    parser.add_argument(
        "--token-item",
        default=os.environ.get("ESPKVM_TOKEN_ITEM", DEFAULT_TOKEN_ITEM),
        help=f"1Password item title for minted MCP tokens (default: {DEFAULT_TOKEN_ITEM}).",
    )
    args = parser.parse_args()

    targets = args.hosts or sorted(FLEET.keys())
    unknown = [h for h in targets if h not in FLEET]
    if unknown:
        print(f"unknown KVM host(s): {', '.join(unknown)}", file=sys.stderr)
        return 2

    user = op_read(f"{args.login_item}/username")
    password = op_read(f"{args.login_item}/password")

    minted: dict[str, str] = {}
    had_drift = False

    for host in targets:
        spec = FLEET[host]
        base = spec["url"]
        desired = spec["settings"]

        opener = kvm_login(base, user, password)
        sysinfo = api_json(opener, base, "/api/v1/system/info")
        current = api_json(opener, base, "/api/v1/settings")
        tokinfo = api_json(opener, base, "/api/v1/auth/agent-token")

        drift = {k: v for k, v in desired.items() if current.get(k) != v}
        fw = sysinfo.get("version") or sysinfo.get("fw_version") or "unknown"
        print(f"[{host}] fw={fw} token={tokinfo}")

        if drift:
            had_drift = True
            for k, want in sorted(drift.items()):
                print(f"  drift {k}: {current.get(k)!r} -> {want!r}")
            if args.apply:
                api_json(opener, base, "/api/v1/settings", method="PUT", payload=drift)
                print(f"  applied {len(drift)} setting(s)")
        else:
            print("  settings: in sync")

        scopes_match = all(
            [
                tokinfo.get("exists") is True,
                tokinfo.get("input") is bool(TOKEN_SCOPES["input"]),
                tokinfo.get("power") is bool(TOKEN_SCOPES["power"]),
            ]
        )
        if args.rotate_tokens or (args.mint_tokens and not scopes_match):
            resp = api_json(
                opener,
                base,
                "/api/v1/auth/agent-token",
                method="POST",
                payload={
                    "input": bool(TOKEN_SCOPES["input"]),
                    "power": bool(TOKEN_SCOPES["power"]),
                },
            )
            token = resp.get("token")
            if not token:
                print("  error: blade did not return a token", file=sys.stderr)
                return 1
            minted[host] = token
            print(
                f"  minted /mcp token (input={TOKEN_SCOPES['input']}, power={TOKEN_SCOPES['power']})"
            )

    if minted:
        save_tokens_to_1password(args.token_vault, args.token_item, minted)
        print(
            f"Saved {len(minted)} token(s) to op://{args.token_vault}/{args.token_item}/<host>"
        )
    elif had_drift and not args.apply:
        print("\nRun with --apply to push drifted settings.")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
