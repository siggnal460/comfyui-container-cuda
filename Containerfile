ARG CUDA_VERSION=13.5.1
ARG CUDA_TAG=cu135
ARG TORCH_VERSION=2.16.0

################################################################################
## BUILD STAGE: compile SageAttention
## The runtime image has no nvcc, so SageAttention's CUDA kernels are compiled
## here against the same torch version and Python (Ubuntu 24.04 / 3.12) as the
## final image. Only the resulting wheel is carried over.
################################################################################
FROM docker.io/nvidia/cuda:${CUDA_VERSION}-devel-ubuntu24.04 AS sageattention-builder

ARG CUDA_TAG
ARG TORCH_VERSION
ARG SAGEATTENTION_VERSION=v2.2.0
# Ampere, Ada, Hopper and Blackwell (consumer). No GPU is needed at build time.
ARG TORCH_CUDA_ARCH_LIST="8.0;8.6;8.9;9.0;12.0"
# SageAttention compiles every kernel for every target architecture, and each
# compiler process can use several GB of RAM. Total compiler processes is
# roughly MAX_JOBS x NVCC_THREADS; keep it low so 16 GB CI runners don't run out
# of memory. Raise these on a bigger machine for a much faster build.
ARG MAX_JOBS=2
ARG NVCC_THREADS=1
ARG EXT_PARALLEL=1

# LIBRARY_PATH: libcuda.so comes from the host driver at runtime; in this image
# it only exists as a link stub, which the linker does not search by default.
# SageAttention's sm90 module links with -lcuda.
ENV TORCH_CUDA_ARCH_LIST=${TORCH_CUDA_ARCH_LIST} \
    MAX_JOBS=${MAX_JOBS} \
    EXT_PARALLEL=${EXT_PARALLEL} \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    PIP_ROOT_USER_ACTION=ignore \
    PIP_NO_CACHE_DIR=1 \
    LIBRARY_PATH=/usr/local/cuda/lib64/stubs

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install --assume-yes --no-install-recommends \
        git \
        g++ \
        python3 \
        python3-dev \
        python3-pip && \
    rm -rf /var/lib/apt/lists/*

RUN python3 -m pip install \
        --index-url https://download.pytorch.org/whl/${CUDA_TAG} \
        torch==${TORCH_VERSION} && \
    python3 -m pip install ninja packaging setuptools wheel

# Patch SageAttention's setup.py; each sed is checked so a silent no-op fails
# the build instead of reappearing as a confusing compiler error later.
# - Drop the hard-coded -std=c++17: PyTorch 2.13+ headers need C++20, and
#   torch.utils.cpp_extension adds the right standard itself (the same fix
#   upstream applied to SageAttention3 in 863ffbd).
# - Replace the hard-coded `nvcc --threads=8` with NVCC_THREADS (see above).
# - Drop -Xptxas=-v, which prints thousands of lines of per-kernel register
#   stats and buries real errors in the log.
RUN git clone https://github.com/thu-ml/SageAttention.git /build/SageAttention && \
    cd /build/SageAttention && \
    git -c advice.detachedHead=false checkout tags/${SAGEATTENTION_VERSION} && \
    sed -i 's/"-std=c++17",[[:space:]]*//' setup.py && \
    ! grep -n 'std=c++17' setup.py && \
    sed -i "s/\"--threads=8\"/\"--threads=${NVCC_THREADS}\"/" setup.py && \
    grep -q "\"--threads=${NVCC_THREADS}\"" setup.py && \
    sed -i 's/"-Xptxas=-v",[[:space:]]*//' setup.py && \
    ! grep -n 'Xptxas=-v' setup.py

# On failure, repeat the error lines at the end of the log, so they are visible
# in the CI summary instead of somewhere in hours of compiler output.
RUN cd /build/SageAttention && \
    python3 -m pip wheel --no-build-isolation --no-deps --wheel-dir /build/wheels . 2>&1 | tee /tmp/build.log || { \
        echo "=================== SageAttention build failed, error summary ==================="; \
        grep -nE 'error|Error|Killed|cannot find|undefined reference' /tmp/build.log | grep -v 'Werror' | head -40; \
        exit 1; \
    } && \
    rm -rf /build/SageAttention

################################################################################
## FINAL STAGE
################################################################################
FROM docker.io/pytorch/pytorch:${TORCH_VERSION}-cuda13.5-cudnn9-runtime

ARG COMFYUI_VERSION=v0.49.3

LABEL version="5.0" maintainer="siggnal460 <siggnal@proton.me>"

LABEL org.opencontainers.image.description="ComfyUI 0.49.3, ComfyUI-Manager 4.6, SageAttention 2.2.0, pytorch 2.16.0, CUDA 13.5"

ENV COMFYUI_ARGS="" \
    USE_SAGEATTENTION="false" \
    REBUILD_VENV="false" \
    PYTORCH_ALLOC_CONF=expandable_segments:True \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    PIP_ROOT_USER_ACTION=ignore \
    PIP_CONSTRAINT=/etc/pip-constraints.txt

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install --assume-yes --no-install-recommends \
        git \
        sudo \
        python3-venv \
        libgl1 \
        libglx-mesa0 \
        ffmpeg \
        libglib2.0-0 && \
    rm -rf /var/lib/apt/lists/*

# Pin the image's torch stack so neither ComfyUI's requirements nor custom node
# requirements (installed at container start) can replace it. Replacing torch
# would also break the compiled SageAttention kernels.
RUN python3 -m pip list --format=freeze | grep -iE '^(torch|torchvision|torchaudio|triton)==' > /etc/pip-constraints.txt && \
    grep -q '^torch==' /etc/pip-constraints.txt && \
    cat /etc/pip-constraints.txt

RUN git clone https://github.com/comfyanonymous/ComfyUI.git /app && \
    cd /app && \
    git -c advice.detachedHead=false checkout tags/${COMFYUI_VERSION}

RUN python3 -m pip install --no-cache-dir \
        --requirement /app/requirements.txt \
        --requirement /app/manager_requirements.txt \
        matrix-nio \
        protobuf

RUN --mount=type=bind,from=sageattention-builder,source=/build/wheels,target=/tmp/wheels \
    python3 -m pip install --no-cache-dir --no-deps /tmp/wheels/sageattention-*.whl && \
    python3 -c "import triton"

WORKDIR /app

EXPOSE 8188

COPY entrypoint.sh /entrypoint.sh

ENTRYPOINT ["/usr/bin/bash", "/entrypoint.sh"]
