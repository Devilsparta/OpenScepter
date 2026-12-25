"""Fetch only the pinned MLX assets. Both sources use the same trusted manifest."""
import hashlib
import json
import sys
from pathlib import Path

import requests

model, source = sys.argv[1:]
manifest = json.loads(Path(__file__).with_name("models.json").read_text())[model]
dest = Path("models") / model
dest.mkdir(parents=True, exist_ok=True)
hosts = ["hf-mirror.com", "huggingface.co"]
if source == "official":
    hosts.reverse()


def valid(path, size, digest):
    if not path.is_file() or path.stat().st_size != size:
        return False
    with path.open("rb") as data:
        if len(digest) == 64:
            return hashlib.file_digest(data, "sha256").hexdigest() == digest
        # Small files use Git's blob object ID.
        return hashlib.sha1(f"blob {size}\0".encode() + data.read()).hexdigest() == digest


def fetch(name, size, digest):
    path = dest / name
    print("正在校验", name)
    if valid(path, size, digest):
        return
    partial = path.with_suffix(path.suffix + ".download")
    for host in hosts:
        print("正在连接", host, name)
        try:
            offset = partial.stat().st_size if partial.exists() else 0
            if offset >= size:
                offset = 0
            headers = {"Range": f"bytes={offset}-"} if offset else {}
            url = f"https://{host}/{model}/resolve/{manifest['revision']}/{name}"
            with requests.get(url, stream=True, timeout=(12, 45), headers=headers) as response:
                response.raise_for_status()
                if response.status_code != 206:
                    offset = 0
                with partial.open("ab" if offset else "wb") as handle:
                    for chunk in response.iter_content(1024 * 1024):
                        handle.write(chunk)
                        offset += len(chunk)
                        if size > 10**7:
                            print(f"模型下载 {100*offset/size:.1f}% · {offset//10**6} / {size//10**6} MB")
            if not valid(partial, size, digest):
                partial.unlink()
                raise ValueError("checksum mismatch")
            partial.replace(path)
            return
        except (requests.RequestException, ValueError) as exc:
            print(host, type(exc).__name__)
    raise SystemExit(f"{name} 下载或校验失败，请检查网络后重试。")


for filename, spec in manifest["files"].items():
    fetch(filename, *spec)
print("模型校验完成")
