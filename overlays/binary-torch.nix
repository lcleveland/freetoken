# Build FreeToken against PyTorch's own wheel instead of nixpkgs' from-source
# torch.
#
# nixpkgs builds torch with `cudaSupport` from source, and hydra cannot cache
# it, so a plain `services.freetoken.enable = true` would mean hours of
# compiling before the first token. `torch-bin` is upstream's cu130 wheel:
# a download plus autoPatchelf. FreeToken's own C++ extensions still compile
# here, but that is two small translation units.
#
# CUDA 13 comes with it, not as a preference: the wheel is the cu130 build,
# nixpkgs' torch-bin refuses to evaluate against a cuda-bindings older than
# 13.0.3, and FreeToken's setup.py refuses to build kernels with an nvcc whose
# major does not match torch's.
final: prev: {
  # NCCL and NVSHMEM come from NVIDIA's own wheels rather than nixpkgs' source
  # builds: both are hard buildInputs of torch-bin, neither is in any binary
  # cache, and building NCCL means compiling its device kernels for every entry
  # in `cudaCapabilities` -- for collectives a single-GPU engine never calls.
  cudaPackages = final.cudaPackages_13.overrideScope (
    cudaFinal: _cudaPrev: final.callPackage ../pkgs/nvidia-wheels { cudaPackages = cudaFinal; }
  );

  python3 =
    let
      python = prev.python3.override {
        # Without `self` the overrides below apply only to the top of the
        # package set: everything that resolves `torch` through the set --
        # flashlib, flashinfer, freetoken itself -- would still get the
        # from-source build.
        self = python;

        packageOverrides = pyFinal: pyPrev: {
          torch = pyFinal.torch-bin;
          # Triton 3.9 removed tl.make_block_ptr, which FreeToken's FLA kernels
          # use ~150 times; upstream pins triton<3.9. Drop once upstream supports 3.9.
          triton = pyPrev.triton-bin.overridePythonAttrs {
            version = "3.8.0";
            src = final.fetchurl {
              url = "https://files.pythonhosted.org/packages/93/d9/08c75f3459f19ad00425b564058e40efa4bcd79b816064cf27499303ea42/triton-3.8.0-cp314-cp314-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl";
              sha256 = "387dae4cb0089a7b6ba1a428ae0782b65c4c58f57d94617cb22ca8593d8ccbca";
            };
          };
          # torch-bin 2.15's wheel metadata pins triton==3.9.0.
          # nixpkgs passes triton-bin to torch-bin explicitly, so re-point it here.
          torch-bin = (pyPrev.torch-bin.override { triton = pyFinal.triton; }).overridePythonAttrs (old: {
            pythonRelaxDeps = (old.pythonRelaxDeps or [ ]) ++ [ "triton" ];
            # shortcut: the wheels' METADATA carries a local tag (2.15.0+cu132), which
            # nixpkgs' pythonMetadataCheckPhase rejects; drop once nixpkgs' -bin packages handle it.
            dontCheckPythonMetadata = true;
          });
          torchvision-bin = pyPrev.torchvision-bin.overridePythonAttrs { dontCheckPythonMetadata = true; };
          torchvision = pyFinal.torchvision-bin;

          # AOT mode compiles every kernel ahead of time, which is the second
          # multi-hour build in this closure. JIT mode installs in seconds and
          # compiles what it actually needs on first use, with the toolkit the
          # `ft` wrapper already puts on PATH for exactly that reason.
          flashinfer-python = pyPrev.flashinfer-python.overrideAttrs (_: {
            preConfigure = ''
              export MAX_JOBS="$NIX_BUILD_CORES"
            '';
          });
        };
      };
    in
    python;

  python3Packages = final.python3.pkgs;
}
