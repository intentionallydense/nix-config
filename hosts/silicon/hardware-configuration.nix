# Hardware profile for silicon — HP Pavilion Gaming Desktop 690-00xx (board
# 8433): Ryzen 7 1700, 16 GB, Radeon RX 550, Realtek RTL8821CE Wi-Fi +
# RTL8111 Ethernet, 1 TB Seagate HDD. Bare metal.
# nixos-anywhere writes a nixos-facter report to ./facter.json at install
# (--generate-hardware-config nixos-facter); once it exists it drives kernel
# modules, firmware, CPU microcode and GPU. The explicit list below is the
# pre-report fallback so the config still builds and boots without it.
{ lib, ... }:
let
  report = ./facter.json;
in
{
  hardware.facter.reportPath = lib.mkIf (builtins.pathExists report) report;

  boot.initrd.availableKernelModules = [
    "nvme"
    "ahci"
    "xhci_pci"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.kernelModules = [ "kvm-amd" ];
  hardware.cpu.amd.updateMicrocode = true;
  hardware.enableRedistributableFirmware = true;
  # RTL8821CE (rtw88) is known to drop off the bus with PCIe ASPM on; it's
  # the only network link until there's a cable.
  boot.extraModprobeConfig = "options rtw88_pci disable_aspm=1";

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
