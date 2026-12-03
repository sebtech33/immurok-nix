{
  description = "NixOS module for immurok";

  outputs = { ... }: {
    nixosModules = {
      default = import ./modules/immurok.nix;
      immurok = import ./modules/immurok.nix;
    };
  };
}
