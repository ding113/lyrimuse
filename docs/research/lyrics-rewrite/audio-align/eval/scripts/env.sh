# Source me: keeps every cache/model/download inside the aligneval scratch dir.
export AE=/private/tmp/claude-501/-Users-ding-Github-lyrimuse/368424d2-e411-4492-9028-d223d51b07c6/scratchpad/aligneval
export UV_CACHE_DIR=$AE/cache/uv
export UV_PYTHON_INSTALL_DIR=$AE/cache/uvpython
export HF_HOME=$AE/models/hf
export HF_HUB_DISABLE_TELEMETRY=1
export MODELSCOPE_CACHE=$AE/models/modelscope
export TORCH_HOME=$AE/models/torch
export XDG_CACHE_HOME=$AE/cache/xdg
export PYTORCH_ENABLE_MPS_FALLBACK=1
export TOKENIZERS_PARALLELISM=false
export DO_NOT_TRACK=1
