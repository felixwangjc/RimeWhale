"""Reproduce the frozen RimeJev comparison with a fresh RimeWhale profile."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/RimeWhale.app/Contents/MacOS/RimeWhale"
REVISION = "b4cc7c25de7212d817e81f3578b5c0403dbed9b8"
URL = f"https://raw.githubusercontent.com/IIIIOvOIIII/RimeJev/{REVISION}/evaluation/cases.jsonl"
DIGEST = "86edc8e2e97f0735f3bcdc3bf22ad1acb23623b3bcbc0519ddfabda4f93d33b7"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def evaluate_jev(row, key, model, client, *, gateway=False):
    # Data sent to the provider is reconstructed from the verified public fixture.
    candidates = row["candidates"]
    if not row["model_context"] or len(candidates) < 2:
        return
    criteria = {f"w{i}": word for i, word in enumerate(candidates)}
    criteria["none"] = "没有合适候选或无法判断"
    body = {"model": model, "state": {"上文": row["model_context"], "拼音": row["pinyin"]},
            "questions": {"word": {"type": "choice",
                          "instructions": "哪个候选接在上文末尾语义最自然？无法判断时选 none。",
                          "criteria": criteria}}}
    endpoint = ("https://ai-gateway.vercel.sh/typesafe/v1/systemone" if gateway
                else "https://api.typesafe.ai/v1/systemone")
    request = urllib.request.Request(
        endpoint, json.dumps(body, ensure_ascii=False).encode(),
        {"Authorization": "Bearer " + key, "Content-Type": "application/json"})
    start = time.monotonic()
    try:
        with client.open(request, timeout=3) as response:
            reply = json.load(response)
        selected = reply["answers"]["word"]["choice"]
        if selected == "none":
            row["abstained"] = True
        else:
            row["suggestion"] = criteria[selected]
        row["provider_model"] = reply["model"]
    except urllib.error.HTTPError as error:
        # Authentication, billing, or rate-limiting failures invalidate the run.
        raise SystemExit(f"Jev returned HTTP {error.code}. Evaluation stopped.") from None
    except (OSError, ValueError, KeyError, TypeError):
        row["model_unavailable"] = True
    finally:
        row["request_ms"] = round(1000 * (time.monotonic() - start), 2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["base", "offline", "pg200", "apple", "nova", "nova-only", "ollama", "jev", "vercel"], default="base")
    parser.add_argument("--model", help="Ollama tag or Jev model ID")
    parser.add_argument("--split", choices=["calibration", "acceptance"], default="acceptance")
    parser.add_argument("--cases", type=Path, help="Local copy of the pinned public corpus")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.provider == "vercel":
        key = os.environ.get("AI_GATEWAY_API_KEY")
        if not key:
            parser.error("Vercel AI Gateway requires AI_GATEWAY_API_KEY in this process.")
    elif args.provider == "jev":
        key = os.environ.get("TYPESAFE_API_KEY") or os.environ.get("JEV_API_KEY")
        if not key:
            parser.error("Official Jev requires TYPESAFE_API_KEY or JEV_API_KEY in this process.")
    if args.provider == "ollama" and not args.model:
        parser.error("Select an installed Ollama model with --model.")
    if args.cases:
        source = args.cases.read_bytes()
    else:
        with urllib.request.urlopen(URL, timeout=30) as response:
            source = response.read()
    if hashlib.sha256(source).hexdigest() != DIGEST:
        parser.error("Public corpus checksum mismatch.")
    rows = [json.loads(line) for line in source.splitlines()]
    selected = [row for row in rows if row["split"] == args.split]
    app = APP if APP.exists() else ROOT / "RimeWhale.app/Contents/MacOS/RimeWhale"
    args.output.parent.mkdir(parents=True, exist_ok=True)
    client = urllib.request.build_opener(NoRedirect)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as temporary:
        fixture = Path(temporary) / "cases.jsonl"
        fixture.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in selected))
        mode = {"offline": "--evaluate-offline", "pg200": "--evaluate-pg200", "apple": "--evaluate-apple", "nova": "--evaluate-nova", "nova-only": "--evaluate-nova-only"}.get(args.provider, "--evaluate")
        command = [str(app), mode, str(fixture)]
        if args.provider == "ollama":
            command.append(args.model)
        staging = Path(temporary) / "results.jsonl"
        with staging.open("w") as output, subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
            total = 0
            for line in process.stdout:
                row = json.loads(line)
                if args.provider in ("jev", "vercel"):
                    gateway = args.provider == "vercel"
                    model = args.model or ("typesafe-ai/jev" if gateway else "jev-latest")
                    evaluate_jev(row, key, model, client, gateway=gateway)
                print(json.dumps(row, ensure_ascii=False), file=output)
                total += 1
            if process.wait() or total != len(selected):
                sys.exit("Incomplete candidate extraction.")
        staging.replace(args.output)
    print(f"{args.provider}: {total} samples written to {args.output}")


if __name__ == "__main__":
    main()
