{ pkgs, lib }:

# Minimal x86_64-linux build of NEO Emacs (Neomacs) v0.0.23.  The fork's
# nix/package.nix minimal variant removes webview/WPE, video/GStreamer and
# neo-term at compile time while keeping the Cranelift JIT, jemalloc allocator
# and SQLite; its wrapper also forces NEOMACS_DISABLE_WPE=1 as a runtime guard.
#
# Pinned to nagy/neomacs main commit 42993643e9aa94f853e4ec472310a9056ce3f4e4
# (upstream main 4af8d9f9a4 plus XKB Hyper, IME commit modifiers, the
# minimal build variant and mouse-autoselect-window), built against
# nagy/neomacs-winit c4efd1985dec74408aa13e19726e87ea9d6594d7.
# updated 2026-12-27
assert lib.assertMsg (
  pkgs.stdenv.hostPlatform.system == "x86_64-linux"
) "neomacs-custom-build supports x86_64-linux only";
let
  upstream = builtins.getFlake "github:nagy/neomacs/42993643e9aa94f853e4ec472310a9056ce3f4e4";
  source = upstream.outPath;
  rustToolchain = pkgs.symlinkJoin {
    name = "rust-${pkgs.rustc.version}";
    paths = [
      pkgs.cargo
      pkgs.rustc
    ];
  };
  workspace = lib.importTOML "${source}/Cargo.toml";
in
import "${source}/nix/package.nix" {
  inherit pkgs rustToolchain source;
  crane = upstream.inputs.crane;
  version = workspace.workspace.package.version;
  wpeWebkit = null;
  minimal = true;
}
