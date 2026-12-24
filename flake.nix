{
  description = "parti development shell (for hacking on it from Nix)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          packages = [ pkgs.guile pkgs.shellcheck pkgs.gnumake ];
        };
        # Adds the guix command for 'make check-guix'.
        guix = pkgs.mkShell {
          packages = [ pkgs.guile pkgs.shellcheck pkgs.gnumake pkgs.guix ];
        };
      });

      checks = forAll (pkgs: (import ./tests/vm/nixos.nix { inherit pkgs; src = self; }) // {
        default = pkgs.runCommand "parti-check" {
          nativeBuildInputs = [ pkgs.guile pkgs.shellcheck pkgs.gnumake ];
          src = self;
        } ''
          cp -r $src src && chmod -R u+w src && cd src
          make check
          touch $out
        '';
      });
    };
}
