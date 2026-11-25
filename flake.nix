{
  description = "My NixOS configuration";
  
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # neovim-flake.url = "path:./flakes/neovim";
		neovim-nightly-overlay.url = "github:nix-community/neovim-nightly-overlay";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
  };
  
  outputs = { self, nixpkgs, home-manager, nixos-hardware, ... }@inputs:
		let
		  overlays = [
        # neovim nightly: overlays.default だとシステムの nixpkgs でビルドされ、
        # nixpkgs が古いとツールチェーン不足で壊れるため、overlay 自身の nixpkgs で
        # ビルドされた packages 出力を neovim-unwrapped として差し込む
        # (pkgs.neovim のラッパーはそのまま使われる)
        (final: prev: {
          neovim-unwrapped = inputs.neovim-nightly-overlay.packages.${prev.stdenv.hostPlatform.system}.default;
        })
			];
		in {
    nixosConfigurations.nixos = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        # nixos-hardware.nixosModules.microsoft-surface-pro-intel
        ./configuration.nix
        home-manager.nixosModules.home-manager
        {
          home-manager.useGlobalPkgs = true;
          home-manager.useUserPackages = true;
          home-manager.backupFileExtension = "backup";
          home-manager.users.applepie = import ./home.nix;
        }
        {
          #nixpkgs.overlays = [
          #  neovim-flake.outputs.overlay
          #];
          nixpkgs.overlays = overlays;
        }
      ];
    };
  };
}
