# tin — Hetzner Cloud VPS (x86_64-linux, NixOS), Sylvia's home-server-in-the-cloud.
# silicon — old HP Ryzen gaming PC at the parents' house, tin's backup box
# (hosts/silicon; the name is reused from the Intel Mac of the old fleet).
# The old three-host fleet (carbon/silicon/germanium) lives at the
# `fleet-final` tag; germanium was de-nixed 2026-07-04 (docs referenced there).
{
  description = "NixOS configuration for tin (Hetzner VPS) and silicon (home backup box)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # calibre 9.16.0 (nixpkgs from 2026-10-20) is absent from cache.nixos.org
    # and drags a from-source open_jtalk build; modules/books overlays calibre
    # back to this rev's cached 9.15.0. Drop input + overlay once 9.16.x is cached.
    nixpkgs-calibre.url = "github:NixOS/nixpkgs/f20cd90e28fe0403873f473b29e42662cd86e8c4";

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      sops-nix,
      ...
    }@inputs:
    let
      inherit (self) outputs;

      tinSettings = {
        username = "iodide";
        hostname = "tin";
        # Libraries live outside /home: no ProtectHome punch-through, no
        # ACL-traversal hack, $HOME stays 0700. Moved 2026-06-12.
        musicLibraryDir = "/srv/media/music";
        bookLibraryDir = "/srv/media/books";
      };

      # SSH keys allowed into silicon as iodide (and as root on its installer).
      adminKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHlvJTtgHyQ3sFfB7Jux1K3kL/xb+4CdDGWdT8cHpjd3 iodide@tin"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAcyLHliraFUz41modhQ3h60SH+6xZio0x7aJvqas94M fluoride@carbon"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEYGcVBpRE3t9VVEq8Mbq7wtf7YkbG4PaTYGzLSayPdk sylvia@germanium"
      ];
      # Root on silicon: passphrase-protected key on tin, used only for deploys.
      deployKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFBDVJOCMMQWbAibuqJEx/UWTlCUeNLUtDjCUza9ShrG silicon-deploy@tin"
      ];
      siliconSettings = {
        username = "iodide";
        hostname = "silicon";
        inherit adminKeys deployKeys;
      };
    in
    {
      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt;

      nixosConfigurations.tin = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          sops-nix.nixosModules.sops
          inputs.disko.nixosModules.disko
          ./configuration.nix
        ];
        specialArgs = {
          inherit self inputs outputs;
        } // tinSettings;
      };

      nixosConfigurations.silicon = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          sops-nix.nixosModules.sops
          inputs.disko.nixosModules.disko
          ./hosts/silicon/configuration.nix
        ];
        specialArgs = {
          inherit self inputs outputs;
        } // siliconSettings;
      };

      # Bootable installer for silicon: `nix build .#silicon-installer`.
      nixosConfigurations.silicon-installer = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [ ./hosts/silicon/installer.nix ];
        specialArgs = { inherit adminKeys; };
      };
      packages.x86_64-linux.silicon-installer =
        self.nixosConfigurations.silicon-installer.config.system.build.isoImage;
    };
}
