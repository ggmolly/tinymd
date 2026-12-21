{ pkgs ? import <nixpkgs> { } }:

let
  m68k = pkgs.pkgsCross.m68k.buildPackages;
in
pkgs.mkShell {
  packages = with pkgs; [
    zig
    zls
    sdl3
    pkg-config
    binaryen
    m68k.binutils
    m68k.gcc
    blastem
    xvfb-run
    imagemagick
  ];
}
