#!/bin/bash
set -euo pipefail
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export UV_PYTHON_INSTALL_DIR="$PWD/python"
export UV_CACHE_DIR="$PWD/cache"
export PIP_DISABLE_PIP_VERSION_CHECK=1
echo "正在准备独立 Python 环境…"
if [[ ! -x venv/bin/python ]]; then
    if [[ -x /opt/homebrew/bin/python3.11 ]]; then
        /opt/homebrew/bin/python3.11 -m venv venv
    else
        # A clean Mac may only have Apple's developer-tools stub.
        echo "正在下载 Python 安装工具…"
        curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --retry 2 -fsSL \
            https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-apple-darwin.tar.gz -o uv.tar.gz
        echo '9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1  uv.tar.gz' | shasum -a 256 -c -
        tar -xzf uv.tar.gz uv-aarch64-apple-darwin/uv
        ./uv-aarch64-apple-darwin/uv venv --managed-python --python 3.11 --seed venv
    fi
fi
echo "正在安装 MLX Audio 和 Metal 运行时…"
venv/bin/python -I -u -m pip install --progress-bar off 'mlx-audio==0.6.13'
exec venv/bin/python -I -u "$1/download.py" "$2" "$3"
