# comfyui-container-cuda

A simple ComfyUI and ComfyUI-Manager container, with optional [SageAttention](https://github.com/thu-ml/SageAttention) support.

> [!IMPORTANT]
> Custom node compatability (while generally good) is not guaranteed to work with this container.

## Installation

Podman is used with these examples as that is what I use. I don't imagine you would need to make many tweaks to use these examples with Docker, however.

> [!TIP]
> Mount a volume at `/app/venv` (see the examples below). Custom node Python packages are installed into a virtual environment there, so they persist across container restarts, recreation and image updates within the same PyTorch version. On start, only custom nodes whose `requirements.txt` changed since the last start get their requirements installed. Without the volume everything still works, but requirements are reinstalled whenever the container is recreated.

> [!TIP]
> You may need to change the settings in your userdata folder in __manager/config.ini in order to install custom nodes or perform other actions

### podman-compose

An example compose file is provided in the compose directory. To get a quickstart instance up and running, simply `cd` to the compose directory and (e.g., running podman with podman-compose installed) run `podman-compose up`. This will create all the necessary container volumes within that directory and run the service as UID 1000.

### podman run

```shell
podman run \
    --name comfyui \
    --env PUID="<desired-uid>" \
    --env PGID="<desired-gid>" \
    --env COMFYUI_ARGS="<desired-arguments>" \
    --env USE_SAGEATTENTION="false" \
    --volume "</path/to/models/folder>:/app/models:rw" \
    --volume "</path/to/custom_nodes/folder>:/app/custom_nodes:rw" \
    --volume "</path/to/venv>:/app/venv:rw" \
    --volume "</path/to/input>:/app/input:rw" \
    --volume "</path/to/output>:/app/output:rw" \
    --volume "</path/to/userdata>:/app/user:rw" \
    --gpus all \
    ghcr.io/siggnal460/comfyui-container-cuda:latest
```

### Nix OCI Container

Tested on NixOS 26.05 'Yarara'

```nix
virtualisation.oci-containers.containers = {
  comfyui = {
    image = "ghcr.io/siggnal460/comfyui-container-cuda:latest";
    volumes = [
      "</path/to/models/folder>:/app/models:rw"
      "</path/to/input>:/app/input:rw"
      "</path/to/output>:/app/output:rw"
      "</path/to/userdata>:/app/user:rw"
      "</path/to/custom_nodes>:/app/custom_nodes:rw"
      "</path/to/venv>:/app/venv:rw"
    ];
    environment = {
      PUID = "<desired-uid>";
      PGID = "<desired-gid>";
      COMFYUI_ARGS = "<desired-arguments>";
      USE_SAGEATTENTION = "false";
    };
    extraOptions = [
      "--name=comfyui"
      "--gpus=all"
    ];
  };
};
```

## Environmental Variables

### COMFYUI_ARGS

You can pass additional arguments to ComfyUI's main.py script via this env variable. For example, `COMFYUI_ARGS="--lowvram --preview-method auto"` will run ComfyUI in low-vram mode with preview mode set to auto.

### USE_SAGEATTENTION

SageAttention 2.2.0 is compiled into the image but disabled by default. Set `USE_SAGEATTENTION="true"` to launch ComfyUI with `--use-sage-attention` instead of the default `--use-pytorch-cross-attention`. This can noticeably speed up sampling, especially for video models.

The kernels are built for compute capabilities 8.0, 8.6, 8.9, 9.0 and 12.0 (RTX 30xx/40xx/50xx, A100, H100 and similar). Leave it disabled on older GPUs. To build for other architectures, override the build argument, e.g. `podman build --build-arg TORCH_CUDA_ARCH_LIST="8.6" -t comfyui .`. The compile is slow and memory hungry; on a machine with plenty of RAM, raise `--build-arg MAX_JOBS=<n>` and `--build-arg NVCC_THREADS=<n>` to speed it up.

If `COMFYUI_ARGS` already contains an attention flag (e.g. `--use-flash-attention`), that flag is used and `USE_SAGEATTENTION` is ignored, since ComfyUI only accepts one.

### REBUILD_VENV

Set `REBUILD_VENV="true"` for one start to delete and recreate the Python environment in `/app/venv` and reinstall every custom node's requirements. Useful if the environment gets into a bad state, or to clear out packages from custom nodes you have removed. The environment is also rebuilt automatically when a new image ships a different Python or PyTorch version.

### PUID and PGID

In cases you don't want to run rootless, you can also set the PUID and PGID environmental variables to the user running the ComfyUI service on the host. I recommend using a service account for this. If these are not set, the container will be run by the user running the container. If using PUID and PGID, ensure whatever folders you mount in the container with the "volume" flag are accessible to that UID and GID.

## Pinned PyTorch

The image's `torch`, `torchvision`, `torchaudio` and `triton` versions are pinned through a pip constraints file (`PIP_CONSTRAINT=/etc/pip-constraints.txt`). This stops custom node requirements from silently replacing PyTorch, which would break the CUDA build and SageAttention. A custom node that requires a different PyTorch version will fail to install its requirements instead; you'll see the error in red in the container log. To lift the pin (at your own risk), set `PIP_CONSTRAINT=""`.

## Versioning

Major versions of the container follow CUDA versioning. Ensure your host's NVIDIA driver supports the container's CUDA version. Currently only CUDA 13.5 is updated.

Images are tagged with the exact version (e.g. `v5.0`), the CUDA line (e.g. `cuda13.5`) and the commit (`sha-<commit>`). `latest` always points at the newest CUDA line. Pin `cuda13.5` if you don't want a future major version to be pulled automatically.

| Major Version | CUDA Version |
| --- | --- |
| 1.x | 12.8 |
| 2.x | 12.9 |
| 3.x | 13.0 |
| 4.x | 13.2 |
| 5.x | 13.5 |
