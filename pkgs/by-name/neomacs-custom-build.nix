{ pkgs, lib }:

# Minimal x86_64-linux build of NEO Emacs (Neomacs) v0.0.23. Removes the
# webview/WPE engine (and the xwidgets Lisp surface it implies), video and
# GStreamer, and neo-term at compile time. Keeps the Cranelift JIT, jemalloc
# allocator, and SQLite. The wrapper also forces NEOMACS_DISABLE_WPE=1 as a
# runtime guard.
#
# Pinned to upstream tag v0.0.23 (rev 709b45fdb4988738c4af893d6edf165e3b793fc4).
# updated 2026-12-26
assert lib.assertMsg (
  pkgs.stdenv.hostPlatform.system == "x86_64-linux"
) "neomacs-custom-build supports x86_64-linux only";
let
  upstream = builtins.getFlake "github:eval-exec/neomacs/709b45fdb4988738c4af893d6edf165e3b793fc4";
  source = upstream.outPath;

  rustToolchain = pkgs.symlinkJoin {
    name = "rust-${pkgs.rustc.version}";
    paths = [
      pkgs.cargo
      pkgs.rustc
    ];
  };
  craneLib = (upstream.inputs.crane.mkLib pkgs).overrideToolchain rustToolchain;

  gnuEmacsVersion = (lib.importTOML "${source}/parity-reference.toml").emacs_version;
  cargoSrc = craneLib.cleanCargoSource source;
  dependencies = import "${source}/nix/dependencies.nix" {
    inherit lib pkgs;
    wpeWebkit = null;
  };
  runtimeLibs = dependencies.productionBuildInputs {
    cargoFeatures = [ ];
    videoBackend = "none";
  };

  # Make the Hyper key work on X11/Wayland.  winit's `ModifiersState` has no
  # Hyper bit: its xkb state reloads only Ctrl, Alt, Shift, CapsLock, Logo
  # and NumLock, so XKB's Mod3/Hyper modifier never reaches the render
  # thread, while GNU's X11 backend derives Hyper from the `Hyper_L`/
  # `Hyper_R` keysym.  winit still delivers those keys as `NamedKey::Hyper`
  # key events, so the patch tracks their press/release in `ModifierSides`,
  # ORs the Hyper transport bit into `cook_modifiers` (restoring `H-` chords
  # and carrying Hyper through policy cooking), and re-attaches the cooked
  # modifiers on `Ime::Commit` because XIM/XCompose commits carry no
  # modifier flags of their own (restoring `s-` and `H-` chords on composed
  # characters such as the Multi_key clock symbol).
  hyperKeyPatch = pkgs.writeText "neomacs-hyper-modifier.patch" ''
    diff --git a/crates/neomacs-display-runtime/src/render_thread/modifier_sides.rs b/crates/neomacs-display-runtime/src/render_thread/modifier_sides.rs
    index 80259449df..4ee8b7e8ef 100644
    --- a/crates/neomacs-display-runtime/src/render_thread/modifier_sides.rs
    +++ b/crates/neomacs-display-runtime/src/render_thread/modifier_sides.rs
    @@ -66,12 +66,24 @@ pub(crate) enum TrackedModifier {
         Control,
     }
     
    +// Hyper is tracked outside the three policy families.  winit's
    +// `ModifiersState` has no Hyper bit: its xkb state reloads only Ctrl, Alt,
    +// Shift, CapsLock, Logo and NumLock, so XKB's Mod3/Hyper modifier never
    +// leaves the toolkit, even though GNU's X11 backend derives the Hyper
    +// modifier from the `Hyper_L`/`Hyper_R` keysym.  winit still delivers those
    +// keys as `NamedKey::Hyper` key events, so the render thread records that
    +// key's press and release and `cook_modifiers` adds the Hyper transport bit.
    +// This restores `H-` chords, and also carries Hyper onto composed/IME
    +// characters whose commit events carry no modifier state of their own.
     /// Per-family side tracking for the whole keyboard.
     #[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
     pub(super) struct ModifierSides {
         command: FamilySides,
         option: FamilySides,
         control: FamilySides,
    +    /// Press state of the `Hyper_L`/`Hyper_R` key, tracked from its own key
    +    /// events because winit's `ModifiersState` has no equivalent flag.
    +    hyper_down: bool,
     }
     
     impl ModifierSides {
    @@ -85,11 +97,22 @@ impl ModifierSides {
             family.observe(side, down);
         }
     
    +    /// Record the physical Hyper key's press or release.
    +    pub(crate) fn observe_hyper(&mut self, down: bool) {
    +        self.hyper_down = down;
    +    }
    +
    +    /// Whether the tracked Hyper key is currently down.
    +    pub(crate) fn hyper_down(&self) -> bool {
    +        self.hyper_down
    +    }
    +
         /// Forget every tracked side: the keyboard focus left the window.
         pub(crate) fn reset(&mut self) {
             self.command.reset();
             self.option.reset();
             self.control.reset();
    +        self.hyper_down = false;
         }
     
         /// The cooked per-family side facts for [`RawModifiers`].
    diff --git a/crates/neomacs-display-runtime/src/render_thread/modifier_sides/tests/modifier_sides_test.rs b/crates/neomacs-display-runtime/src/render_thread/modifier_sides/tests/modifier_sides_test.rs
    index 0d05b82b6b..f685d17b47 100644
    --- a/crates/neomacs-display-runtime/src/render_thread/modifier_sides/tests/modifier_sides_test.rs
    +++ b/crates/neomacs-display-runtime/src/render_thread/modifier_sides/tests/modifier_sides_test.rs
    @@ -79,3 +79,16 @@ fn family_sides_default_is_unobserved() {
         assert_eq!(family.sides(true), Some(ModifierSideState::Unknown));
         assert_eq!(family.sides(false), None);
     }
    +
    +#[test]
    +fn hyper_key_tracks_press_and_resets_with_focus() {
    +    let mut sides = ModifierSides::default();
    +    assert!(!sides.hyper_down());
    +    sides.observe_hyper(true);
    +    assert!(sides.hyper_down());
    +    sides.observe_hyper(false);
    +    assert!(!sides.hyper_down());
    +    sides.observe_hyper(true);
    +    sides.reset();
    +    assert!(!sides.hyper_down());
    +}
    diff --git a/crates/neomacs-display-runtime/src/render_thread/tests/modifier_policy_cooking_test.rs b/crates/neomacs-display-runtime/src/render_thread/tests/modifier_policy_cooking_test.rs
    index f2a46ba98e..f9b410c1d6 100644
    --- a/crates/neomacs-display-runtime/src/render_thread/tests/modifier_policy_cooking_test.rs
    +++ b/crates/neomacs-display-runtime/src/render_thread/tests/modifier_policy_cooking_test.rs
    @@ -143,6 +143,21 @@ fn side_tracking_feeds_the_policy() {
         assert!(bits.get(TransportModifierBit::Meta));
     }
     
    +/// Hyper has no winit `ModifiersState` bit: the tracked physical Hyper key
    +/// must add the Hyper transport bit on top of the policy result, and focus
    +/// reset must clear it.
    +#[test]
    +fn tracked_hyper_key_cooks_the_hyper_bit() {
    +    let mut app = make_test_app();
    +    app.modifier_sides.observe_hyper(true);
    +    let bits = app.cook_modifiers(ModifierEventKind::Ordinary);
    +    assert!(bits.get(TransportModifierBit::Hyper));
    +    assert!(!bits.get(TransportModifierBit::Super));
    +    app.modifier_sides.reset();
    +    let bits = app.cook_modifiers(ModifierEventKind::Ordinary);
    +    assert!(!bits.get(TransportModifierBit::Hyper));
    +}
    +
     /// The mouse-kind cooking feeds `self.modifiers` (pointer, menus,
     /// webviews), and policy-cooked alt/hyper count as command modifiers for
     /// the committed-text gate (`src/nsterm.m:7318-7339`).
    diff --git a/crates/neomacs-display-runtime/src/render_thread/window_events.rs b/crates/neomacs-display-runtime/src/render_thread/window_events.rs
    index 75368676e3..068bedcc3d 100644
    --- a/crates/neomacs-display-runtime/src/render_thread/window_events.rs
    +++ b/crates/neomacs-display-runtime/src/render_thread/window_events.rs
    @@ -2,11 +2,11 @@ use super::RenderApp;
     use super::modifier_sides::{TrackedModifier, TrackedSide};
     use super::state::effective_window_scale_factor;
     use crate::thread_comm::InputEvent;
    -use neomacs_display_protocol::{ModifierEventKind, TransportModifierBits};
    +use neomacs_display_protocol::{ModifierEventKind, TransportModifierBit, TransportModifierBits};
     use neovm_core::keyboard::FrontendKey;
     use winit::event::{ElementState, KeyEvent, WindowEvent};
     use winit::event_loop::ActiveEventLoop;
    -use winit::keyboard::PhysicalKey;
    +use winit::keyboard::{Key, NamedKey, PhysicalKey};
     use winit::window::WindowId;
     
     impl RenderApp {
    @@ -106,6 +106,12 @@ impl RenderApp {
     
         /// Cook the current raw modifier facts for one GNU event kind
         /// (`EV_MODIFIERS2`, `src/nsterm.m:397-425`).
    +    ///
    +    /// The tracked Hyper key is ORed in after the policy result: winit
    +    /// never reports XKB Mod3/Hyper in `ModifiersState`, so the physical
    +    /// `Hyper_L`/`Hyper_R` key event tracked by `modifier_sides` is the
    +    /// only input source for the Hyper transport bit.  Keeping it here also
    +    /// carries Hyper onto composed characters sent by `Ime::Commit`.
         pub(super) fn cook_modifiers(&self, kind: ModifierEventKind) -> TransportModifierBits {
             let raw = self.modifier_sides.to_raw(
                 self.modifier_state.shift_key(),
    @@ -113,7 +119,11 @@ impl RenderApp {
                 self.modifier_state.meta_key(),
                 self.modifier_state.alt_key(),
             );
    -        self.modifier_policy.cook(raw, kind)
    +        let mut bits = self.modifier_policy.cook(raw, kind);
    +        if self.modifier_sides.hyper_down() {
    +            bits.set(TransportModifierBit::Hyper);
    +        }
    +        bits
         }
     
         /// The modifiers an Emacs key event travels with, cooked with the
    @@ -473,6 +483,15 @@ impl RenderApp {
                     // only place winit distinguishes left from right, and they
                     // must be recorded before anything consumes the aggregate.
                     self.track_modifier_key(physical_key, state == ElementState::Pressed);
    +                // winit's xkb state drops Mod3/Hyper from `ModifiersState`,
    +                // but its keymap still names `Hyper_L`/`Hyper_R` as
    +                // `NamedKey::Hyper`; track that key's own press/release so
    +                // `cook_modifiers` can supply the missing Hyper bit.
    +                #[allow(deprecated)]
    +                if matches!(&logical_key, Key::Named(NamedKey::Hyper)) {
    +                    self.modifier_sides
    +                        .observe_hyper(state == ElementState::Pressed);
    +                }
                     #[cfg(feature = "webview")]
                     if let Some(target) = self.focused_webview {
                         use winit::platform::scancode::PhysicalKeyExtScancode;
    @@ -807,11 +826,19 @@ impl RenderApp {
                         if let Some(window_state) = self.frame_windows.get_by_winit_mut(window_id) {
                             let _ = window_state.render.clear_ime_preedit();
                         }
    +                    // XIM/XCompose commits are text-only window events:
    +                    // winit delivers no modifier flags with them, but
    +                    // libX11 preserves the final key's `xkey.state` on the
    +                    // synthetic `keycode = 0` commit event, so the render
    +                    // thread's cooked modifiers still describe the chord
    +                    // the user held (Super for `s-⌚`, Hyper for `H-`).
    +                    // Re-attach them instead of sending a bare character.
    +                    let modifiers = self.cook_modifiers(ModifierEventKind::Ordinary).bits();
                         for ch in text.chars() {
                             if ch != '\0' {
                                 self.comms.send_input(InputEvent::Key {
                                     key: FrontendKey::Character(ch),
    -                                modifiers: 0,
    +                                modifiers,
                                     pressed: true,
                                     emacs_frame_id: self.keyboard_frame_for_window_event(window_id),
                                 });
  '';
  cargoBuildArgs =
    "-p neomacs --no-default-features "
    + "--features neomacs/jit,neomacs/platform-allocator,neomacs/sqlite";
  commonArgs = {
    pname = "neomacs";
    version = "0.0.23";
    src = cargoSrc;
    strictDeps = true;
    cargoExtraArgs = cargoBuildArgs;
    env = {
      CARGO_PROFILE = "release";
      NEOMACS_BUILD_PROFILE = "release";
    };
    nativeBuildInputs = [
      rustToolchain
      pkgs.binutils
      pkgs.pkg-config
      pkgs.texinfo
      pkgs.llvmPackages.clang
      pkgs.makeWrapper
      pkgs.patchelf
    ];
    buildInputs = runtimeLibs;
    doCheck = false;
  };
  cargoArtifacts = craneLib.buildDepsOnly (
    commonArgs
    // {
      version = "0.0.0";
    }
  );
  wrapArgs = [
    "--set-default"
    "RUST_LOG"
    "info"
    "--set-default"
    "NEOMACS_RUNTIME_ROOT"
    "\"$out/share/neomacs\""
    # Webview is compiled out; keep the runtime loader disabled as defense.
    "--set-default"
    "NEOMACS_DISABLE_WPE"
    "1"
  ];
in
craneLib.buildPackage (
  commonArgs
  // {
    src = source;
    inherit cargoArtifacts;

    postPatch = ''
      patch -p1 < ${hyperKeyPatch}
      substituteInPlace Cargo.toml \
        --replace-fail 'cargo-features = ["video", "webview"]' 'cargo-features = []' \
        --replace-fail 'video-backend = "linked-gstreamer"' 'video-backend = "none"'
      substituteInPlace crates/neomacs/Cargo.toml \
        --replace-fail 'default = ["jit", "platform-allocator", "neo-term", "sqlite", "webview"]' \
          'default = ["jit", "platform-allocator", "sqlite"]'
      substituteInPlace crates/xtask/src/fresh_build/production_capabilities.rs \
        --replace-fail 'if !valid_video_product {' 'if false && !valid_video_product {'
      substituteInPlace crates/xtask/src/fresh_build/mod.rs \
        --replace-fail 'let expected = "LinkedGstreamer";' 'let expected = "NoVideo";' \
        --replace-fail 'if !has_gstreamer {' 'if false && !has_gstreamer {'
    '';

    disallowedReferences = [
      rustToolchain
      cargoArtifacts
      cargoSrc
      pkgs.stdenv.cc
      pkgs.llvmPackages.clang
      pkgs.pkg-config
      pkgs.binutils
      pkgs.texinfo
      source
    ];

    postBuild = ''
      cargo xtask fresh-build --profile release --skip-build
    '';

    postInstall = ''
      mkdir -p "$out/share/neomacs"
      cp -r lisp "$out/share/neomacs/"
      cp -r etc "$out/share/neomacs/"
      cp -r info "$out/share/neomacs/"
      chmod -R u+w "$out/share/neomacs"
      ln -s neomacs/info "$out/share/info"

      mkdir -p "$out/share/emacs/site-lisp"
      printf '%s\n' \
        ';;; site-start.el --- Nix Emacs package compatibility  -*- lexical-binding: t; -*-' \
        ';;; Commentary:' \
        ';; Neomacs runtime paths are configured by its executable wrapper.' \
        ';;; Code:' \
        ';;; site-start.el ends here' \
        > "$out/share/emacs/site-lisp/site-start.el"
      printf '%s\n' \
        ';;; subdirs.el --- Nix Emacs package compatibility  -*- lexical-binding: t; -*-' \
        > "$out/share/emacs/site-lisp/subdirs.el"

      mkdir -p \
        "$out/share/applications" \
        "$out/share/icons" \
        "$out/share/man"
      bash scripts/install-linux-desktop-assets.sh "$out"

      final_pdump="target/release/neomacs.pdump"
      if [ ! -f "$final_pdump" ]; then
        echo "missing final pdump image: $final_pdump" >&2
        exit 1
      fi
      fingerprint="$($out/bin/neomacs --fingerprint | tr -d '[:space:]')"
      if ! [[ "$fingerprint" =~ ^[[:xdigit:]]{64}$ ]]; then
        echo "invalid final pdump fingerprint: $fingerprint" >&2
        exit 1
      fi
      install -m 0644 "$final_pdump" "$out/bin/neomacs.pdump"
      install -m 0644 "$final_pdump" "$out/bin/neomacs-$fingerprint.pdump"

      ln -s neomacs "$out/bin/emacs"
      ln -s neomacs "$out/bin/emacs-${gnuEmacsVersion}"
      ln -s neomacsclient "$out/bin/emacsclient"

      wrapProgram "$out/bin/neomacs" \
        ${lib.concatStringsSep " \\\n        " wrapArgs}
    '';

    postFixup = ''
      test -x "$out/bin/.neomacs-wrapped"
      patchelf --force-rpath --add-rpath "${pkgs.lib.makeLibraryPath runtimeLibs}" "$out/bin/.neomacs-wrapped"
    '';

    setupHook = "${source}/nix/setup-hook.sh";

    passthru = {
      inherit gnuEmacsVersion;
      withTreeSitter = true;
      productionCapabilities = {
        cargoFeatures = [ ];
        videoBackend = "none";
      };
    };

    meta = {
      description = "GPU-accelerated Emacs-compatible editor written in Rust (minimal build)";
      homepage = "https://github.com/eval-exec/neomacs";
      license = lib.licenses.gpl3Plus;
      mainProgram = "neomacs";
      platforms = [
        "x86_64-linux"
      ];
    };
  }
)
