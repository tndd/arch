"""テストプロセスが異常終了したとき、macOS のクラッシュ記録から呼び出し履歴を出力する。

`swift test` はシグナル番号しか表示しないため、CI の失敗ログだけで落ちた場所を追えるようにする。
"""

import json
import sys
import time
from pathlib import Path

REPORT_DIR = Path.home() / "Library/Logs/DiagnosticReports"


def summarize(text: str, limit: int = 40) -> str:
    # .ips は 1 行目が概要、残りが本体の 2 段の JSON。
    body = json.loads(text.split("\n", 1)[1])
    lines = [f"exception={body.get('exception')}", f"asi={body.get('asi')}"]
    images = body.get("usedImages", [])
    thread = body["threads"][body.get("faultingThread", 0)]
    for frame in thread.get("frames", [])[:limit]:
        image = images[frame["imageIndex"]].get("name", "?")
        location = f"{frame.get('sourceFile', '')}:{frame.get('sourceLine', '')}"
        lines.append(f"{image}  {frame.get('symbol', '?')}  {location}")
    return "\n".join(lines)


def main(wait_seconds: int = 30) -> int:
    # 記録の書き出しはプロセス終了より少し遅れる。
    deadline = time.monotonic() + wait_seconds
    while not (reports := sorted(REPORT_DIR.glob("*.ips"))) and time.monotonic() < deadline:
        time.sleep(2)
    if not reports:
        print("クラッシュ記録はありません")
    for report in reports:
        print(f"===== {report.name}")
        try:
            print(summarize(report.read_text(errors="replace")))
        except (ValueError, KeyError, IndexError) as error:
            print(f"解析できません: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
