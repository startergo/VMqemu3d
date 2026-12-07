# Build environment for VMqemu3d (source this).
# VMQ = the repository root, from this file's own location (bash: BASH_SOURCE; zsh: %x), not a fixed path
if [ -n "${BASH_VERSION:-}" ]; then _vmq_env=${BASH_SOURCE[0]}; elif [ -n "${ZSH_VERSION:-}" ]; then eval '_vmq_env=${(%):-%x}'; else _vmq_env=$0; fi
export VMQ="$(cd "$(dirname "$_vmq_env")/.." && pwd)"
export MMH="$VMQ"          # older name of VMQ, still read by local session scripts
unset _vmq_env
export PATH=$VMQ/venv/bin:/opt/homebrew/opt/llvm/bin:/opt/homebrew/bin:$PATH
export PKG_CONFIG=/opt/homebrew/bin/pkg-config
export PKG_CONFIG_PATH=$VMQ/prefix/lib/pkgconfig:/opt/homebrew/opt/spirv-llvm-translator/lib/pkgconfig:/opt/homebrew/opt/libclc/share/pkgconfig:/opt/homebrew/opt/spirv-tools/lib/pkgconfig:/opt/homebrew/lib/pkgconfig
