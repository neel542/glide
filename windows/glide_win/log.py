"""What Glide did, kept in its own folder: one JSON line per step in log\\<day>.jsonl (30 days kept),
and one JSON line per request in history.jsonl, with the same fields the Mac writes (asked, said, status, by, ms, steps, usd, t)."""
import json
import threading
import time
from datetime import datetime, timezone
from pathlib import Path


def stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Log:
    def __init__(self, folder: Path, keep_days=30):
        self.dir = Path(folder)
        self.dir.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        cutoff = time.time() - keep_days * 86400
        for f in self.dir.glob("*.jsonl"):
            if f.stat().st_mtime < cutoff:
                f.unlink(missing_ok=True)

    def write(self, entry: dict):
        e = dict(entry, t=stamp())
        with self._lock, open(self.dir / f"{e['t'][:10]}.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(e, sort_keys=True, default=str) + "\n")


class History:
    def __init__(self, file: Path):
        self.file = Path(file)
        try:  # the newest hundred are what anyone reads, so an old file is cut back to its last five hundred lines
            lines = self.file.read_text(encoding="utf-8").splitlines()
            if len(lines) > 1000:
                self.file.write_text("\n".join(lines[-500:]) + "\n", encoding="utf-8")
        except OSError:
            pass

    def add(self, entry: dict):
        with open(self.file, "a", encoding="utf-8") as f:
            f.write(json.dumps(dict(entry, t=stamp()), sort_keys=True, default=str) + "\n")

    def recent(self, count=100) -> list:
        try:
            lines = self.file.read_text(encoding="utf-8").splitlines()[-count:]
        except OSError:
            return []
        return [json.loads(x) for x in reversed(lines) if x.strip()]
