"""Run smoke cases against an existing local OpenAI-compatible service."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
CASES = ("accuracy", "performance", "sharegpt", "rag", "pg19", "tool", "agent")
INPUTS = {
    "sharegpt": "sharegpt/standard-sharegpt128.jsonl",
    "rag": "rag/standard-rag128.jsonl",
    "pg19": "longcontext/32k/c4/requests.jsonl",
    "agent": "agent/agent_public_coding_gate.jsonl",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def setting(key):
    value = os.getenv(key, "").strip()
    require(value, f"Set {key} first")
    return value


def write(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding="utf-8")


def first(path):
    with path.open(encoding="utf-8") as stream:
        return json.loads(next(stream, ""))


def check_inputs(data, cases):
    files = set()
    for case in cases:
        if case == "tool":
            continue
        if case in ("accuracy", "performance"):
            if files and data / "gsm8k/test.jsonl" in files:
                continue
            for split in ("train", "test"):
                path = data / "gsm8k" / (split + ".jsonl")
                files.add(path)
                with path.open(encoding="utf-8") as stream:
                    rows = [json.loads(line) for line in stream]
                require(len(rows) >= 8 and all("question" in row and "answer" in row for row in rows), path)
            continue
        path = data / INPUTS[case]
        files.add(path)
        row = first(path)
        if case == "pg19":
            require(len(row["question"]) >= 64000, path)
        elif case == "agent":
            traces = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
            require(len(traces) == len({trace["session_id"] for trace in traces}) == 2, path)
            for trace in traces:
                require(trace["context_mode"] == "deltas_without_responses" and len(trace["turns"]) == 3, path)
        else:
            require(isinstance(row["messages"], list) and row["messages"], path)
            if case == "rag":
                require(isinstance(row["answers"], list) and row["answers"], path)
    return {str(path.relative_to(data)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(files)}


def request(url, body=None):
    payload = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, payload, {"Content-Type": "application/json"})
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=120) as response:
        return json.load(response)


def docker(image, out, mounts, command, label):
    args = ["docker", "run", "--rm", "--pull=never", "--network", "host", "-w", "/benchmark",
            "-v", f"{out}:/benchmark/outputs"]
    for source, target in mounts.items():
        args += ["-v", f"{source}:{target}:ro"]
    args += ["--entrypoint", command[0], image, *command[1:]]
    log = out / (label + ".log")
    print("Log:", log, flush=True)
    with log.open("w") as stream:
        subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT, check=True)


def single(root, pattern):
    matches = list(root.glob(pattern))
    require(len(matches) == 1, f"Expected one {pattern} under {root}")
    return matches[0]


def ais_result(out, case):
    if case == "accuracy":
        score = json.loads(single(out, "accuracy/*/results/*/*.json").read_text())["accuracy"]
        lines = single(out, "accuracy/*/predictions/*/*.jsonl").read_text().splitlines()
        require(len(lines) == 8 and all(json.loads(line).get("success") is True for line in lines),
                "Expected 8 successful predictions")
        require(isinstance(score, (int, float)) and 0 <= score <= 100, "Invalid score")
        return {"status": "PASS", "accuracy_percent": score, "requests": len(lines)}
    folder = "performance/*/performances/*/demo_gsm8k."
    metrics = json.loads(single(out, folder + "json").read_text())
    with single(out, folder + "csv").open() as stream:
        means = {row["Performance Parameters"]: row["Average"] for row in csv.DictReader(stream)}
    require(metrics["Total Requests"]["total"] == metrics["Success Requests"]["total"] == 8
            and metrics["Total Generated Tokens"]["total"] == 1024, "Expected 8 requests and 1024 tokens")
    return {"status": "PASS", "ttft": means["TTFT"], "tpot": means["TPOT"],
            "output_throughput": metrics["Output Token Throughput"]["total"]}


def tool_check(out, model, port):
    messages = [{"role": "user", "content": "Call lookup with key blue and tell me the returned value."}]
    tools = [{"type": "function", "function": {
        "name": "lookup", "description": "Look up a value",
        "parameters": {"type": "object", "properties": {"key": {"type": "string"}}, "required": ["key"]},
    }}]

    def send(label):
        answer = request(f"http://127.0.0.1:{port}/v1/chat/completions",
                         dict(model=model, messages=messages, tools=tools, temperature=0, max_tokens=512))
        write(out / (label + ".json"), answer)
        return answer["choices"][0]

    choice = send("tool")
    message = choice["message"]
    calls = message.get("tool_calls") or []
    if (choice["finish_reason"] != "tool_calls" or len(calls) != 1 or not calls[0].get("id")
            or calls[0]["function"]["name"] != "lookup"
            or json.loads(calls[0]["function"]["arguments"]) != {"key": "blue"}):
        return {"status": "REVIEW", "detail": "Expected one lookup(blue) call with ID"}
    messages.extend([message, {"role": "tool", "tool_call_id": calls[0]["id"], "content": "7291"}])
    reply = send("feedback")
    passed = reply["finish_reason"] == "stop" and "7291" in (reply["message"].get("content") or "")
    return {"status": "PASS" if passed else "REVIEW", "feedback": passed}


def execute(case, data, out, model, port, image):
    if case == "tool":
        return tool_check(out, model, port)
    if case in ("accuracy", "performance"):
        template = (ROOT / "configs" / (case + ".py.in")).read_text()
        config = template.replace("@PORT@", str(port)).replace("@MODEL@", repr(model))
        (out / (case + ".py")).write_text(config)
        mounts = {data / "gsm8k": "/benchmark/ais_bench/datasets/gsm8k"}
        command = ["ais_bench", "/benchmark/outputs/" + case + ".py"]
        if case == "performance":
            mounts[Path(setting("TOKENIZER_DIR")).resolve()] = "/tokenizer"
            command += ["--mode", "perf"]
        docker(image, out, mounts, command, case)
        return ais_result(out, case)
    path = data / INPUTS[case]
    if case == "agent":
        docker(image, out, {path: "/gate.jsonl", ROOT / "scripts": "/scripts"},
               ["python3", "/scripts/agent_replay.py", "/gate.jsonl", "/benchmark/outputs/gate",
                "--model", model, "--port", str(port), "--concurrency", "1", "--budget", "4096"], case)
        gate = json.loads((out / "gate/summary.json").read_text())
        passed = gate["turns_attempted"] == gate["turns_valid"] == 6 and gate["sessions_complete"] == 2
        return {"status": "PASS" if passed else "REVIEW", "valid": gate["turns_valid"],
                "outcomes": gate["session_outcomes"], "errors": gate["errors"]}
    sample = first(path)
    messages = ([{"role": "user", "content": sample["question"][:64000]}]
                if case == "pg19" else sample["messages"])
    started = time.monotonic()
    answer = request(f"http://127.0.0.1:{port}/v1/chat/completions",
                     dict(model=model, messages=messages, temperature=0, max_tokens=512))
    write(out / (case + ".json"), answer)
    choice = answer["choices"][0]
    content = (choice["message"]["content"] or "").strip()
    passed = choice["finish_reason"] == "stop" and bool(content)
    result = {"seconds": round(time.monotonic() - started, 3), "usage": answer["usage"],
              "finish": choice["finish_reason"]}
    if case == "rag":
        result["exact"] = content in sample["answers"]
        passed = passed and result["exact"]
    result["status"] = "PASS" if passed else "REVIEW"
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "smoke", *CASES))
    args = parser.parse_args()
    cases = CASES if args.action in ("check", "smoke") else (args.action,)
    if args.action == "agent":
        cases = ("tool", "agent")
    data = Path(setting("DATA_DIR")).expanduser().resolve() if args.action != "tool" else None
    model = setting("MODEL")
    port = int(os.getenv("PORT", "8000"))
    require(0 < port < 65536, "Invalid PORT")
    metadata = {"model": model, "port": port, "inputs": check_inputs(data, cases)}
    image = None
    if "performance" in cases:
        require((Path(setting("TOKENIZER_DIR")) / "tokenizer.json").is_file(), "Missing tokenizer.json")
    if set(cases).intersection(("accuracy", "performance", "agent")):
        image = setting("AIS_IMAGE")
        metadata["image"] = subprocess.check_output(
            ["docker", "image", "inspect", "--format", "{{.Id}}", image], text=True).strip()
    models = request(f"http://127.0.0.1:{port}/v1/models")
    require(model in [entry["id"] for entry in models["data"]], "MODEL not served")
    if args.action == "check":
        print("OK: files, local image and model ID. No inference sent.")
        return 0
    base = ROOT / "out"
    base.mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=base))
    print("Results:", out, flush=True)
    write(out / "meta.json", metadata)
    results = {}
    for case in cases:
        if case == "agent" and results["tool"]["status"] != "PASS":
            results[case] = {"status": "SKIP", "detail": "Tool check did not pass"}
            write(out / "summary.json", results)
            print(case, results[case])
            continue
        print("Running:", case, flush=True)
        try:
            results[case] = execute(case, data, out, model, port, image)
        except (OSError, ValueError, KeyError, IndexError, TypeError, subprocess.SubprocessError) as error:
            results[case] = {"status": "ERROR", "detail": str(error)}
        print(case, results[case], flush=True)
        write(out / "summary.json", results)
        if results[case]["status"] == "ERROR":
            return 1
    return 3 if any(row["status"] == "REVIEW" for row in results.values()) else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        sys.exit(f"Preflight failed: {error}")
