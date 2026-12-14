"""Stream archived coding sessions through AISBench's chat API transport."""
import argparse
import asyncio
from collections import Counter
import hashlib
import json
from pathlib import Path
from time import perf_counter

import aiohttp
from ais_bench.benchmark.models import VLLMCustomAPIChat
from ais_bench.benchmark.models.output import RequestOutput

TOOLS = [{"type": "function", "function": {
    "name": "bash",
    "description": "Request a shell observation from the recorded coding workspace.",
    "parameters": {
        "type": "object",
        "properties": {"command": {"type": "string"}},
        "required": ["command"],
    },
}}]
REPLAY_INSTRUCTIONS = (
    "\n\nUse the native bash tool when you need to inspect or interact with the workspace. "
    "This is a replay of an archived session: commands are not executed. "
    "Each tool response is the next recorded workspace observation, so it may "
    "differ from the observation your chosen command would normally produce. "
    "Use one tool call at a time and continue working from the recorded observation."
)
BUDGET = 4096
GENERATION = {
    "temperature": 0, "top_p": 1, "seed": 1024, "ignore_eos": False,
    "tool_choice": "auto", "parallel_tool_calls": False,
    "chat_template_kwargs": {"reasoning_effort": "low"},
}


class AgentOutput(RequestOutput):
    def __init__(self):
        super().__init__(True)
        self.calls = {}
        self.finish = None
        self.request = {}
        self.first = None
        self.last = None
        self.usage = {}


class AgentChat(VLLMCustomAPIChat):
    async def get_request_body(self, messages, max_out_len, output, **args):
        native = [{**{k: v for k, v in m.items() if k != "content"},
                   "prompt": m["content"]} for m in messages]
        body = await super().get_request_body(native, max_out_len, output, **args)
        output.request = body
        return body

    async def parse_stream_response(self, data, output):
        await super().parse_stream_response(data, output)
        if data.get("usage"):
            output.usage = data["usage"]
        for choice in data.get("choices", []):
            delta = choice["delta"]
            if any(delta.get(key) for key in ("content", "reasoning", "reasoning_content", "tool_calls")):
                now = perf_counter()
                if output.first is None:
                    output.first = now
                output.last = now
            if choice.get("finish_reason") is not None:
                output.finish = choice["finish_reason"]
            for part in delta.get("tool_calls") or []:
                call = output.calls.setdefault(part["index"], {
                    "id": "", "type": "function", "function": {"name": "", "arguments": ""},
                })
                if part.get("id") and part["id"] != call["id"]:
                    call["id"] += part["id"]
                for field, fragment in part.get("function", {}).items():
                    if fragment:
                        call["function"][field] += fragment


def validate(output, calls):
    if not output.success:
        return output.error_info or "AISBench request failed"
    if (output.finish not in ("stop", "tool_calls") or output.output_tokens <= 0
            or output.input_tokens <= 0 or output.first is None):
        return f"Invalid completion or usage ({output.finish})"
    if not calls:
        if not output.content.strip() or output.finish != "stop":
            return "Missing final answer or tool call"
        return None
    if len(calls) != 1 or not calls[0]["id"] or output.finish != "tool_calls":
        return "Expected one tool call with an ID and tool_calls finish"
    function = calls[0]["function"]
    try:
        args = json.loads(function["arguments"])
    except json.JSONDecodeError:
        return "Invalid JSON tool arguments"
    if (function["name"] != "bash" or not isinstance(args, dict)
            or not isinstance(args.get("command"), str) or not args["command"].strip()):
        return "Tool invocation does not match the bash schema"
    return None


async def replay(trace, model, client, concurrency, journal, results, budget):
    async with concurrency:
        turns = trace["turns"]
        previous = None
        messages = []
        for index, turn in enumerate(turns):
            incoming = turn["messages"]
            if index == 0:
                messages = [dict(message) for message in incoming]
                if messages[0]["role"] != "system":
                    raise ValueError("Initial system message is missing")
                messages[0]["content"] += REPLAY_INSTRUCTIONS
            else:
                if len(incoming) != 1 or incoming[0]["role"] != "user":
                    raise ValueError("Expected one archived observation after the opening turn")
                messages.append({"role": "tool", "tool_call_id": previous["id"],
                                 "content": incoming[0]["content"]})

            output = AgentOutput()
            start = perf_counter()
            await model.generate(messages, budget, output, session=client, tools=TOOLS)
            end = perf_counter()
            calls = [call for _, call in sorted(output.calls.items())]
            error = validate(output, calls)
            state = None
            if error:
                state = "error"
            elif index + 1 == len(turns):
                state = "archive_exhausted"
            elif not calls:
                state = "natural_early_end"
            assistant = {"role": "assistant", "content": output.content or None}
            if output.reasoning_content:
                assistant["reasoning_content"] = output.reasoning_content
            if calls:
                assistant["tool_calls"] = calls
            first = output.first
            row = {
                "session_id": trace["session_id"], "turn": index + 1,
                "source_observation_sha256": (
                    hashlib.sha256(incoming[0]["content"].encode()).hexdigest() if index else None
                ),
                "finish_reason": output.finish, "error": error, "terminal_state": state,
                "input_tokens": output.input_tokens,
                "output_tokens": output.output_tokens, "usage": output.usage,
                "ttft_ms": 1000 * (first - start) if first is not None else None,
                "e2e_ms": 1000 * (end - start),
                "tpot_ms": (
                    1000 * (output.last - first) / (output.output_tokens - 1)
                    if first is not None and output.output_tokens > 1 else None
                ),
            }
            results.append(row)
            journal.write(json.dumps({**row, "request": output.request,
                                      "assistant": assistant}, ensure_ascii=False) + "\n")
            journal.flush()
            print(json.dumps(row, ensure_ascii=False), flush=True)
            if state:
                return state
            messages.append(assistant)
            previous = calls[0] if calls else None


def quantiles(rows, key):
    values = sorted(row[key] for row in rows if row[key] is not None)
    if not values:
        return {"p50": None, "p95": None}
    result = {}
    for label, quantile in (("p50", 0.50), ("p95", 0.95)):
        position = (len(values) - 1) * quantile
        low = int(position)
        high = min(low + 1, len(values) - 1)
        result[label] = round(values[low] + (values[high] - values[low]) * (position - low), 3)
    return result


async def run(args):
    with args.source.open(encoding="utf-8") as source:
        traces = [json.loads(line) for line in source if line.strip()]
    if (not traces or len({trace["session_id"] for trace in traces}) != len(traces)
            or any(trace["context_mode"] != "deltas_without_responses" or not trace["turns"]
                   for trace in traces)):
        raise ValueError("Unexpected replay dataset provenance")
    args.output.mkdir(parents=True, exist_ok=True)
    results = []
    start = perf_counter()
    limit = asyncio.Semaphore(args.concurrency)
    timeout = aiohttp.ClientTimeout(total=420)
    with (args.output / "turns.jsonl").open("x", encoding="utf-8") as journal:
        async with aiohttp.ClientSession(timeout=timeout) as client:
            jobs = [
                replay(trace, AgentChat(model=args.model, stream=True, max_out_len=args.budget, retry=1,
                                       host_ip="127.0.0.1", host_port=args.port,
                                       generation_kwargs=GENERATION), client, limit, journal, results,
                       args.budget)
                for trace in traces
            ]
            outcomes = await asyncio.gather(*jobs)
    elapsed = perf_counter() - start
    valid = [row for row in results if not row["error"]]
    finished = {trace["session_id"]: state for trace, state in zip(traces, outcomes)}
    summary = {
        "source_sha256": hashlib.sha256(args.source.read_bytes()).hexdigest(),
        "max_tokens": args.budget, "generation": GENERATION, "concurrency": args.concurrency,
        "sessions_complete": outcomes.count("archive_exhausted"), "sessions_expected": len(traces),
        "sessions": finished, "session_outcomes": dict(Counter(outcomes)),
        "turns_expected": sum(len(trace["turns"]) for trace in traces),
        "turns_attempted": len(results), "turns_valid": len(valid), "elapsed_s": round(elapsed, 3),
        "finish_reasons": dict(Counter(row["finish_reason"] or "missing" for row in results)),
        "errors": dict(Counter(row["error"] for row in results if row["error"])),
        "output_tokens_per_s": round(sum(row["output_tokens"] for row in valid) / elapsed, 3),
        "ttft_ms": quantiles(valid, "ttft_ms"), "tpot_ms": quantiles(valid, "tpot_ms"),
        "e2e_ms": quantiles(valid, "e2e_ms"),
    }
    (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--concurrency", required=True, type=int, choices=(1, 8))
    parser.add_argument("--model", required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--budget", type=int, default=BUDGET, choices=(4096, 8192))
    raise SystemExit(asyncio.run(run(parser.parse_args())))
