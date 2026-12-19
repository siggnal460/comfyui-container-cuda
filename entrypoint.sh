#!/usr/bin/env bash

export PIP_BREAK_SYSTEM_PACKAGES=1

emphatic_echo() {
  BOLD="\033[1m"
  RESET="\033[0m"

  echo -e "${BOLD}$1${RESET}"
}

## CREATE MODEL DIRS
emphatic_echo "Creating directories for models..."
MODEL_DIRECTORIES=(
  "audio_encoders"
  "checkpoints"
  "clip"
  "clip_vision"
  "configs"
  "controlnet"
  "diffusers"
  "diffusion_models"
  "embeddings"
  "gligen"
  "hypernetworks"
  "loras"
  "photomaker"
  "style_models"
  "text_encoders"
  "unet"
  "upscale_models"
  "vae"
  "vae_approx"
)
for MODEL_DIRECTORY in ${MODEL_DIRECTORIES[@]}; do
  mkdir -p /app/models/$MODEL_DIRECTORY
done

rm --force /app/custom_nodes/ComfyUI-Manager

## PREPARE PYTHON VIRTUAL ENVIRONMENT
# Custom node packages go into a venv at $VENV_DIR instead of the image's
# system Python. Mount it as a volume and the packages survive the container
# being recreated, so they don't have to be reinstalled on every boot. The
# venv sees the image's own packages (--system-site-packages), so torch and
# SageAttention still come from the image.
VENV_DIR=/app/venv
# The venv is only valid for the Python and torch it was created against.
venv_fingerprint="$(/usr/bin/python3 --version) $(sha256sum < /etc/pip-constraints.txt)"

if [[ "${REBUILD_VENV,,}" =~ ^(1|true|yes|on)$ ]]; then
  emphatic_echo "REBUILD_VENV is set, recreating the Python environment..."
  rebuild_venv=1
elif [ ! -x "$VENV_DIR/bin/python" ]; then
  rebuild_venv=1
elif [ "$(cat "$VENV_DIR/.fingerprint" 2>/dev/null)" != "$venv_fingerprint" ]; then
  emphatic_echo "Python or PyTorch changed since the environment was created, recreating it..."
  rebuild_venv=1
fi

if [ -n "$rebuild_venv" ]; then
  mkdir -p "$VENV_DIR"
  # Only clear the directory if it is a venv we made, or empty. Never wipe
  # something else that was mounted here by mistake.
  if [ -f "$VENV_DIR/pyvenv.cfg" ]; then
    find "$VENV_DIR" -mindepth 1 -delete
  elif [ -n "$(ls -A "$VENV_DIR")" ]; then
    emphatic_echo "$VENV_DIR is not empty and is not a Python environment, refusing to overwrite it." >&2
    exit 1
  fi
  emphatic_echo "Creating Python environment in $VENV_DIR..."
  /usr/bin/python3 -m venv --system-site-packages "$VENV_DIR" || exit 1
  echo "$venv_fingerprint" > "$VENV_DIR/.fingerprint"
fi

export VIRTUAL_ENV="$VENV_DIR"
export PATH="$VENV_DIR/bin:$PATH"
PYTHON="$VENV_DIR/bin/python"

## INSTALL CUSTOM NODE DEPENDENCIES
# Each node's requirements are only installed when its requirements.txt has
# changed since the last successful install.
emphatic_echo "Checking requirements for custom nodes..."
installed_dir="$VENV_DIR/.installed-requirements"
mkdir -p "$installed_dir"
for custom_node_directory in /app/custom_nodes/*; do
  requirements_file="$custom_node_directory/requirements.txt"
  [ -f "$requirements_file" ] || continue

  custom_node_dir_name=${custom_node_directory##*/}
  custom_node_name=${custom_node_dir_name//[-_]/ }
  stamp_file="$installed_dir/$custom_node_dir_name.sha256"
  requirements_hash=$(sha256sum < "$requirements_file")

  if [ "$(cat "$stamp_file" 2>/dev/null)" = "$requirements_hash" ]; then
    continue
  fi

  emphatic_echo "Installing requirements for $custom_node_name..."
  if "$PYTHON" -m pip install --requirement "$requirements_file" 2> >(while read line; do echo -e "\e[31m$line\e[0m"; done); then
    echo "$requirements_hash" > "$stamp_file"
  else
    # No stamp written, so it is retried on the next boot.
    emphatic_echo "Failed to install requirements for $custom_node_name, will retry on next start."
  fi
done

## RUN CONTAINER
launch_cmd="$PYTHON main.py --listen 0.0.0.0 --port 8188 --disable-auto-launch --enable-manager --disable-cuda-malloc"

args="${COMFYUI_ARGS//\"/}" # Remove quotes

# ComfyUI only accepts one attention flag, so pick exactly one:
# an explicit flag in COMFYUI_ARGS wins, then USE_SAGEATTENTION, then PyTorch's.
if [[ " $args " =~ \ --use-[a-z-]+-attention\  ]]; then
  if [[ "${USE_SAGEATTENTION,,}" =~ ^(1|true|yes|on)$ ]]; then
    emphatic_echo "COMFYUI_ARGS already sets an attention backend, ignoring USE_SAGEATTENTION..."
  fi
elif [[ "${USE_SAGEATTENTION,,}" =~ ^(1|true|yes|on)$ ]]; then
  launch_cmd+=" --use-sage-attention"
  emphatic_echo "SageAttention enabled..."
else
  launch_cmd+=" --use-pytorch-cross-attention"
fi

if [[ ! -z "$args" ]]; then
  launch_cmd+=" $args"
  emphatic_echo "Running container with extra arguments $args..."
fi

if [ -z "$PUID" ] || [ -z "$PGID" ]; then
  emphatic_echo "Running container as UID $UID..."
else
  emphatic_echo "Creating non-root user..."
  getent group $PGID >/dev/null 2>&1 || groupadd --gid $PGID comfyui-user
  id -u $PUID >/dev/null 2>&1 || useradd --uid $PUID --gid $PGID --create-home comfyui-user
  # Only touch files whose ownership is wrong; a blanket recursive chown
  # rewrites every file (models, venv) on every boot.
  find /app \( ! -user "$PUID" -o ! -group "$PGID" \) -exec chown --no-dereference "$PUID:$PGID" {} +
  export PATH=$PATH:/home/comfyui-user/.local/bin
  # sudo resets the environment, so pass through the variables ComfyUI and pip rely on.
  sudo_cmd="sudo --set-home --preserve-env=PATH,VIRTUAL_ENV,PYTORCH_ALLOC_CONF,PIP_BREAK_SYSTEM_PACKAGES,PIP_ROOT_USER_ACTION,PIP_CONSTRAINT --user #$PUID "
  launch_cmd="${sudo_cmd}${launch_cmd}"
  emphatic_echo "Running container as UID $PUID and GID $PGID..."
fi

emphatic_echo "Launch command: $launch_cmd"
exec $launch_cmd
