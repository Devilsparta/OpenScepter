"""Private JSON-RPC over pipes. Only the installer has to access the network."""
import base64
import json
import os
import signal
import sys
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
output = sys.stdout
sys.stdout = sys.stderr  # Keep dependency logs out of the protocol.
model = None
pages = []
cancel_preview = False


def interrupt_preview(*_):
    global cancel_preview
    cancel_preview = True


signal.signal(signal.SIGUSR1, interrupt_preview)


def touch_weights():
    # MLX exposes the unified-memory buffers directly. Read one byte per page
    # without copying the weights or running the full speech encoder.
    return sum(int(page.sum()) for page in pages)


def infer(request):
    global model, pages
    if request["method"] == "warm":
        import mlx.core as mx
        from mlx.utils import tree_flatten
        import numpy as np
        from mlx_audio.stt.utils import load_model

        if not mx.metal.is_available():
            raise RuntimeError("MLX Metal 不可用")
        path = Path("models") / sys.argv[1]
        if not (path / "model.safetensors").is_file():
            raise RuntimeError("请先安装所选模型")
        model = load_model(str(path.resolve()))
        model.generate(np.zeros(16000, dtype=np.float32), verbose=False, max_tokens=16)
        stride = os.sysconf("SC_PAGE_SIZE")
        pages = [np.frombuffer(memoryview(a), dtype=np.uint8)[::stride]
                 for _, a in tree_flatten(model.parameters()) if a.nbytes >= stride]
        touch_weights()
        return "ready"
    if request["method"] == "ping" and model is not None:
        touch_weights()
        return "pong"
    if request["method"] not in ("transcribe", "preview") or model is None:
        raise ValueError("模型尚未就绪")

    import numpy as np
    pcm = base64.b64decode(request["params"]["pcm"], validate=True)
    samples = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
    if request["method"] == "preview":
        if cancel_preview:
            return ""
        parts = []
        for delta in model.generate(samples, stream=True, verbose=False):
            if cancel_preview:
                return ""
            parts.append(delta.text)
        return "".join(parts).strip()
    return model.generate(samples, verbose=False).text.strip()


for line in sys.stdin:
    reply = {"jsonrpc": "2.0", "id": None}
    try:
        request = json.loads(line)
        reply["id"] = request["id"]
        reply["result"] = infer(request)
    except Exception as exc:
        reply["error"] = {"code": -32000, "message": str(exc)[:400]}
    cancel_preview = False
    print(json.dumps(reply), file=output, flush=True)
