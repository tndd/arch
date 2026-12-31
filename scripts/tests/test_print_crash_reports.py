import importlib.util
import json
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "print_crash_reports", Path(__file__).parents[1] / "print_crash_reports.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def test_summarize_prints_faulting_thread_frames():
    body = {
        "exception": {"signal": "SIGTRAP"},
        "faultingThread": 1,
        "usedImages": [{"name": "ArchPackageTests"}],
        "threads": [
            {"frames": []},
            {"frames": [{"imageIndex": 0, "symbol": "crash()", "sourceFile": "A.swift", "sourceLine": 3}]},
        ],
    }
    result = module.summarize('{"app_name":"x"}\n' + json.dumps(body))
    assert "SIGTRAP" in result
    assert "ArchPackageTests  crash()  A.swift:3" in result
