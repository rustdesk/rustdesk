"""Assina o custom.txt de uma marca do RustDesk com a chave Ed25519 do fork.

Uso:
    python sign_custom_client.py --seed-file <seed.b64> --app-name <Marca> --out <custom.txt>

A seed fica fora do repositorio. Requer PyNaCl (pip install pynacl).
"""
import argparse
import base64
import json
import pathlib
import re

from nacl.signing import SigningKey

APP_NAME_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_-]*$")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed-file", required=True)
    parser.add_argument("--app-name", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--extra-json", help="Arquivo JSON mesclado ao payload (ex.: default-settings).")
    args = parser.parse_args()

    if not APP_NAME_RE.match(args.app_name) or args.app_name.lower() == "rustdesk":
        raise SystemExit("app-name invalido: use letras, numeros, _ ou - (nao use RustDesk).")

    seed = base64.b64decode(pathlib.Path(args.seed_file).read_text(encoding="utf-8").strip())
    if len(seed) != 32:
        raise SystemExit("seed invalida: esperado 32 bytes em base64.")

    data = {}
    if args.extra_json:
        data = json.loads(pathlib.Path(args.extra_json).read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            raise SystemExit("extra-json invalido: esperado um objeto JSON.")
    data["app-name"] = args.app_name
    payload = json.dumps(data, separators=(",", ":")).encode("utf-8")
    signed = bytes(SigningKey(seed).sign(payload))
    pathlib.Path(args.out).write_text(base64.b64encode(signed).decode("ascii"), encoding="ascii")


if __name__ == "__main__":
    main()
