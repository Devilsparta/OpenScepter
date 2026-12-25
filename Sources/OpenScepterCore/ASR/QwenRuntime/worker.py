"""Private JSON-RPC over pipes. Only the installer has to access the network."""
import base64
import json
import os
import sys
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
output = sys.stdout
sys.stdout = sys.stderr  # Keep dependency logs out of the protocol.
model = None


def infer(request):
    global model
    if request["method"] == "warm":
        import mlx.core as mx
        import numpy as np
        from mlx_audio.stt.utils import load_model

        if not mx.metal.is_available():
            raise RuntimeError("MLX Metal 不可用")
        path = Path("models") / sys.argv[1]
        if not (path / "model.safetensors").is_file():
            raise RuntimeError("请先安装所选模型")
        model = load_model(str(path.resolve()))
        model.generate(np.zeros(16000, dtype=np.float32), verbose=False, max_tokens=16)
        return "ready"
    if request["method"] != "transcribe" or model is None:
        raise ValueError("模型尚未就绪")

    import numpy as np
    pcm = base64.b64decode(request["params"]["pcm"], validate=True)
    samples = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
    return model.generate(samples, verbose=False).text.strip()


for line in sys.stdin:
    reply = {"jsonrpc": "2.0", "id": None}
    try:
        request = json.loads(line)
        reply["id"] = request["id"]
        reply["result"] = infer(request)
    except Exception as exc:
        reply["error"] = {"code": -32000, "message": str(exc)[:400]}
    print(json.dumps(reply), file=output, flush=True)
