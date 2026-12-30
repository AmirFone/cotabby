#!/usr/bin/env python3
"""Fails when a model can be run, or a spelling decision made, without the inference profile hearing of it.

    python3 Tools/training/check_profile_coverage.py

The profile (`InferenceProfiler`) is only worth reading if nothing is missing from it. The unit tests
count the runs of the services as they are; this reads the source, so a new call that runs a model
is caught the day it is written. It is a script and not a unit test because the tests run inside the
app, and macOS asks the writer before an app may read a project kept on the Desktop.
"""
import collections
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2] / "Cotabby"

# Every call that runs or loads a model, and where it may stand: inside code that a run of
# `InferenceProfiler.begin` covers. A new one belongs in such a run, and then on this list.
MODEL_CALLS = {
    "llama_decode(": {"LlamaTokenModel.swift": 1},
    "llama_encode(": {},
    "llama_get_logits": {"LlamaTokenModel.swift": 1},
    "engine.decodePrompt(": {"LlamaRuntimeCore.swift": 2},
    "engine.sampleNext(": {"LlamaRuntimeCore.swift": 1},
    "engine.loadModel(": {"LlamaRuntimeCore.swift": 1},
    "LlamaTokenModel(url:": {"SentenceModelService.swift": 1, "WordLanguageModelCore.swift": 1},
    "WordLanguageModelCore(modelURL:": {"WordLanguageModelService.swift": 1},
    "SentenceModelDecoder.correct(": {"SentenceModelService.swift": 1},
    ".streamResponse(": {"FoundationModelSuggestionEngine.swift": 1},
    ".respond(": {},
    "VNRecognizeTextRequest {": {"ScreenTextExtractor.swift": 1},
    "MLModel(": {},
}

# What the app has to hand its profiler to, each with the text that shows it did.
WIRING = [
    (r"LlamaRuntimeManager\([^)]*profiler: inferenceProfiler", "the ghost-text model"),
    (r"FoundationModelSuggestionEngine\([^)]*profiler: inferenceProfiler", "Apple Intelligence"),
    (r"ScreenshotContextGenerator\([^)]*profiler: inferenceProfiler", "reading the screen"),
    (r"SentenceModelService\([^\n]*profiler: profiler", "the sentence model"),
    (r"sentenceModelProofread\(\s[^)]*isSentenceCheckEnabled,\s*profiler: inferenceProfiler", "the sentence model's caller"),
    (r"WordLanguageModelService\(\n(?:[^\n]*\n)*?\s*profiler: inferenceProfiler", "the word strip's model"),
    (r"inferenceProfiler\.noteWord\(use\)", "each finished word"),
    (r"inferenceProfiler\.timed\(\.choosing\)", "putting the strip's words together"),
    (r"suggestionCoordinator\.profiler = inferenceProfiler", "the spelling engine"),
    (r"trainingLog\.profile = inferenceProfiler", "the export, and what goes wrong"),
]


def main():
    sources = {path: path.read_text(encoding="utf-8") for path in ROOT.rglob("*.swift")}
    problems = [] if len(sources) > 100 else [f"only {len(sources)} source files under {ROOT}"]
    found = {call: collections.Counter() for call in MODEL_CALLS}
    for path, text in sources.items():
        for number, line in enumerate(text.splitlines(), 1):
            if line.lstrip().startswith("//"):
                continue
            for call in MODEL_CALLS:
                found[call][path.name] += line.count(call)
            decides = ".decide(settings:" in line or ".decideHeldWord()" in line
            if path.name.startswith("SuggestionCoordinator") and decides and not re.search(r"timedDecision(\(ahead: true\))? \{", line):
                problems.append(f"{path.name}:{number}: a spelling decision outside timedDecision")
    for call, allowed in MODEL_CALLS.items():
        here = {name: count for name, count in found[call].items() if count}
        if here != allowed:
            problems.append(f"{call} stands in {here or 'no file'}, expected {allowed or 'nowhere'}: is it profiled?")
    environment = next(text for path, text in sources.items() if path.name == "CotabbyAppEnvironment.swift")
    problems += [f"{what} is not given the profiler" for pattern, what in WIRING if not re.search(pattern, environment)]
    for problem in problems:
        print("FAIL", problem)
    print(f"{len(MODEL_CALLS)} model calls and {len(WIRING)} connections checked in {len(sources)} files, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
