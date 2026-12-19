"""Patch SageAttention 2.x's setup.py for building a multi-architecture image.

Usage: python3 patch_sageattention_setup.py <path/to/setup.py>

Every edit asserts that its anchor exists, so an upstream change makes the
build fail here with a clear message instead of as a compiler error hours in.
"""
import os
import re
import sys

path = sys.argv[1]
src = open(path).read()


def replace_once(old, new, what):
    global src
    count = src.count(old)
    if count != 1:
        sys.exit(f"patch_sageattention_setup: expected 1 match for {what}, found {count}")
    src = src.replace(old, new)


def remove_list_item(item, what):
    global src
    pattern = re.compile(r'"' + re.escape(item) + r'",[ \t]*')
    src, count = pattern.subn("", src)
    if count == 0:
        sys.exit(f"patch_sageattention_setup: no match for {what}")


# 1. PyTorch 2.13+ headers need C++20. Without an explicit -std flag,
#    torch.utils.cpp_extension adds the standard the installed torch needs
#    (the same fix upstream applied to SageAttention3 in 863ffbd).
remove_list_item("-std=c++17", "-std=c++17")

# 2. Hard-coded `nvcc --threads=8` multiplies with MAX_JOBS and exhausts
#    memory on small CI runners; make it configurable.
nvcc_threads = int(os.environ.get("NVCC_THREADS", "1"))
replace_once('"--threads=8"', f'"--threads={nvcc_threads}"', "--threads=8")

# 3. -Xptxas=-v prints register stats for every kernel variant, burying real
#    errors under thousands of lines of output.
remove_list_item("-Xptxas=-v", "-Xptxas=-v")

# 4. Upstream passes the same -gencode list to every extension, which only
#    works when building for a single GPU. Give each extension only the
#    architectures it can run on:
#    - _qattn_sm90 uses Hopper-only instructions (wgmma, TMA): sm_90a only.
#    - _qattn_sm89 (FP8 kernels) is only used on 8.9+, so skip 8.0/8.6.
#    _qattn_sm80 and _fused keep the full list.
helper = '''
    def _gencode_between(flags, lowest, highest=None):
        """Keep only -gencode pairs whose SM number is within [lowest, highest]."""
        import re as _re
        out, i = [], 0
        while i < len(flags):
            if flags[i] == "-gencode":
                num = int(_re.search(r"(?:sm|compute)_(\\d+)", flags[i + 1]).group(1))
                if num >= lowest and (highest is None or num <= highest):
                    out += flags[i:i + 2]
                i += 2
                continue
            out.append(flags[i])
            i += 1
        return out

    # Fused kernels and QAttn variants
'''
replace_once("\n    # Fused kernels and QAttn variants\n", helper, "extension section anchor")

replace_once(
    '''                    "csrc/qattn/sm89_qk_int8_sv_f8_accum_f16_fuse_v_scale_attn_inst_buf.cu",
                ],
                extra_compile_args={"cxx": CXX_FLAGS, "nvcc": NVCC_FLAGS},''',
    '''                    "csrc/qattn/sm89_qk_int8_sv_f8_accum_f16_fuse_v_scale_attn_inst_buf.cu",
                ],
                extra_compile_args={"cxx": CXX_FLAGS, "nvcc": _gencode_between(NVCC_FLAGS, 89)},''',
    "_qattn_sm89 compile args",
)

replace_once(
    '''                    "csrc/qattn/qk_int_sv_f8_cuda_sm90.cu",
                ],
                extra_compile_args={"cxx": CXX_FLAGS, "nvcc": NVCC_FLAGS},''',
    '''                    "csrc/qattn/qk_int_sv_f8_cuda_sm90.cu",
                ],
                extra_compile_args={"cxx": CXX_FLAGS, "nvcc": _gencode_between(NVCC_FLAGS, 90, 90)},''',
    "_qattn_sm90 compile args",
)

open(path, "w").write(src)
print("patch_sageattention_setup: setup.py patched")
