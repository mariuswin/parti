# Disk-operation tests in NixOS VMs: parti destroys, formats, mounts and
# unmounts real (virtual) block devices.  No network, runs in the Nix
# sandbox; needs KVM.
#
#   nix build .#checks.x86_64-linux.vm-luks-btrfs -L
#
# Each scenario gets a VM with blank disks /dev/vdb and /dev/vdc (the VM's own
# root is /dev/vda).  Expectations are written out here by hand rather than
# derived from parti, so the test checks parti against the disk file, not
# against itself.
{ pkgs, src }:

let
  tools = with pkgs; [
    guile parted cryptsetup lvm2 btrfs-progs dosfstools e2fsprogs xfsprogs
    util-linux mdadm jq
  ];

  common = ''
    import json

    PARTI = "parti"
    DISKS = "${src}/tests/vm/disks"
    ROOT = "/mnt"

    machine.wait_for_unit("multi-user.target")
    machine.succeed("printf %s 'correct horse battery staple' > /tmp/parti.key")

    def parti(args, status=0):
        """Run parti ARGS in the VM, check its exit status, return its output."""
        st, out = machine.execute(f"{PARTI} {args} 2>&1")
        print(out)
        assert st == status, f"parti {args}: exit status {st}, expected {status}"
        return out

    def mounts():
        """Mounted file systems under ROOT as {target: (source, fstype, options)}."""
        data = json.loads(machine.succeed(
            "findmnt --json --list --output TARGET,SOURCE,FSTYPE,OPTIONS"))
        return {m["target"]: (m["source"], m["fstype"], m["options"])
                for m in data["filesystems"]
                if m["target"] == ROOT or m["target"].startswith(ROOT + "/")}

    def check_mounted(expected):
        """EXPECTED: {mount point: (source prefix, fstype, [option, ...])}."""
        actual = mounts()
        want = {(ROOT if mp == "/" else ROOT + mp): v for mp, v in expected.items()}
        assert set(actual) == set(want), f"mounted {sorted(actual)}, expected {sorted(want)}"
        for target, (source, fstype, options) in want.items():
            a_source, a_fstype, a_options = actual[target]
            assert a_source.startswith(source), f"{target}: source {a_source}, expected {source}"
            assert a_fstype == fstype, f"{target}: type {a_fstype}, expected {fstype}"
            # The kernel may spell an option out further: compress=zstd:3.
            a_list = a_options.split(",")
            for o in options:
                assert any(a == o or a.startswith(o + ":") for a in a_list), \
                    f"{target}: option {o} missing in {a_options}"

    def swaps():
        out = machine.succeed("swapon --noheadings --raw --show=NAME").split()
        return sorted(machine.succeed(f"readlink -f {s}").strip() for s in out)

    def check_swaps(expected):
        want = sorted(machine.succeed(f"readlink -f {s}").strip() for s in expected)
        assert swaps() == want, f"swaps {swaps()}, expected {want}"

    def check_label(device, fstype, label):
        out = machine.succeed(f"blkid -o export {device}")
        fields = dict(l.split("=", 1) for l in out.split() if "=" in l)
        assert fields.get("TYPE") == fstype, f"{device}: type {fields.get('TYPE')}, expected {fstype}"
        if label is not None:
            assert fields.get("LABEL") == label, f"{device}: label {fields.get('LABEL')}, expected {label}"

    def check_torn_down(disks):
        """Nothing under ROOT, no swap, no device-mapper devices, no signatures."""
        assert mounts() == {}, f"still mounted: {mounts()}"
        assert swaps() == [], f"swap still on: {swaps()}"
        dm = machine.succeed("dmsetup ls").strip()
        assert dm in ("No devices found", ""), f"dm devices left: {dm}"
        for d in disks:
            children = machine.succeed(f"lsblk --noheadings --raw --output NAME {d}").split()
            assert children == [d.split("/")[-1]], f"{d} still has {children}"
            sig = machine.succeed(f"wipefs --no-act --noheadings {d}")
            assert sig.strip() == "", f"{d} still has signatures: {sig}"

    def check_closed():
        """After unmount: nothing mounted, no swap, no open LUKS or LVM."""
        assert mounts() == {}, f"still mounted: {mounts()}"
        assert swaps() == [], f"swap still on: {swaps()}"
        out = machine.succeed("dmsetup ls").strip()
        assert out in ("No devices found", ""), f"dm devices left: {out}"

    def luks_uuid_matches(disk_file, device, name):
        """The UUID on the LUKS header is the one os-config wrote."""
        uuid = machine.succeed(f"cryptsetup luksUUID {device}").strip()
        config = parti(f"os-config {disk_file}")
        assert f'(uuid "{uuid}")' in config, f"{uuid} not in os-config output"
        assert f'(target "{name}")' in config

    def lifecycle(disk_file, disks, expected_mounts, expected_swaps, marker_dir):
        """The full cycle every scenario goes through."""
        f = f"{DISKS}/{disk_file}"

        with subtest("refuses to format without --yes"):
            out = parti(f"format {f}", status=2)
            assert "--yes" in out
            for d in disks:
                assert machine.succeed(f"wipefs --no-act --noheadings {d}").strip() == ""

        with subtest("dry run touches nothing"):
            out = parti(f"run --mode destroy,format,mount --dry-run {f}")
            assert "parted" in out
            for d in disks:
                assert machine.succeed(f"lsblk --noheadings --raw -o NAME {d}").split() == [d.split("/")[-1]]

        with subtest("format"):
            parti(f"format --yes {f}")

        with subtest("mount"):
            parti(f"mount {f}")
            check_mounted(expected_mounts)
            check_swaps(expected_swaps)

        with subtest("mount is idempotent"):
            parti(f"mount {f}")
            check_mounted(expected_mounts)

        with subtest("data survives unmount and mount"):
            machine.succeed(f"echo parti > {ROOT}{marker_dir}/marker")
            parti(f"unmount {f}")
            check_closed()
            parti(f"mount {f}")
            check_mounted(expected_mounts)
            machine.succeed(f"grep -qx parti {ROOT}{marker_dir}/marker")

        with subtest("unmount is idempotent"):
            parti(f"unmount {f}")
            parti(f"unmount {f}")
            check_closed()

        with subtest("destroy tears down a mounted stack"):
            parti(f"mount {f}")
            parti(f"destroy --yes {f}")
            check_torn_down(disks)

        with subtest("destroy on a clean disk"):
            parti(f"destroy --yes {f}")
            check_torn_down(disks)

        with subtest("run destroy,format,mount over a live stack"):
            parti(f"format --yes {f}")
            parti(f"mount {f}")
            machine.succeed(f"echo old > {ROOT}{marker_dir}/marker")
            parti(f"run --mode destroy,format,mount --yes {f}")
            check_mounted(expected_mounts)
            check_swaps(expected_swaps)
            machine.fail(f"test -e {ROOT}{marker_dir}/marker")
  '';

  mkTest = name: { disks ? 1, script }:
    pkgs.testers.runNixOSTest {
      name = "parti-${name}";
      nodes.machine = { ... }: {
        virtualisation.emptyDiskImages = builtins.genList (_: 3072) disks;
        virtualisation.memorySize = 2048;
        boot.supportedFilesystems = [ "btrfs" "xfs" "vfat" ];
        boot.swraid.enable = true;
        boot.swraid.mdadmConf = "PROGRAM ${pkgs.coreutils}/bin/true";
        environment.systemPackages = tools ++ [
          (pkgs.writeShellScriptBin "parti" ''
            exec ${pkgs.guile}/bin/guile --no-auto-compile -L ${src}/modules -s ${src}/bin/parti "$@"
          '')
        ];
      };
      testScript = common + script;
    };

in {
  vm-luks-btrfs = mkTest "luks-btrfs" {
    script = ''
      lifecycle("luks-btrfs.scm", ["/dev/vdb"],
                {"/": ("/dev/mapper/cryptroot", "btrfs", ["compress=zstd", "subvol=/@root"]),
                 "/home": ("/dev/mapper/cryptroot", "btrfs", ["noatime", "subvol=/@home"]),
                 "/gnu": ("/dev/mapper/cryptroot", "btrfs", ["subvol=/@gnu"]),
                 "/boot/efi": ("/dev/vdb1", "vfat", [])},
                ["/dev/vdb2"], "/home")

      with subtest("labels, partition table and subvolumes"):
          check_label("/dev/vdb1", "vfat", "ESP")
          check_label("/dev/vdb2", "swap", "swap")
          check_label("/dev/vdb3", "crypto_LUKS", None)
          check_label("/dev/mapper/cryptroot", "btrfs", "root")
          pt = json.loads(machine.succeed("sfdisk --json /dev/vdb"))["partitiontable"]
          assert pt["label"] == "gpt"
          names = [p.get("name") for p in pt["partitions"]]
          assert names == ["ESP", "swap", "root"], names
          esp = pt["partitions"][0]
          assert esp["type"] == "C12A7328-F81F-11D2-BA4B-00A0C93EC93B", esp["type"]
          subvols = machine.succeed(f"btrfs subvolume list {ROOT}")
          for sv in ["@root", "@home", "@gnu", "@snapshots"]:
              assert sv in subvols, f"{sv} missing: {subvols}"

      with subtest("LUKS: UUID from os-config, LUKS2 with PBKDF2"):
          luks_uuid_matches(f"{DISKS}/luks-btrfs.scm", "/dev/vdb3", "cryptroot")
          dump = machine.succeed("cryptsetup luksDump /dev/vdb3")
          assert "Version:       \t2" in dump, dump
          assert "PBKDF:      pbkdf2" in dump, dump
          machine.succeed("cryptsetup open --test-passphrase --key-file /tmp/parti.key /dev/vdb3")
          machine.fail("printf wrong | cryptsetup open --test-passphrase --key-file - /dev/vdb3")
    '';
  };

  vm-lvm-on-luks = mkTest "lvm-on-luks" {
    script = ''
      lifecycle("lvm-on-luks.scm", ["/dev/vdb"],
                {"/": ("/dev/mapper/vg0-root", "ext4", []),
                 "/home": ("/dev/mapper/vg0-home", "xfs", []),
                 "/boot/efi": ("/dev/vdb1", "vfat", [])},
                ["/dev/mapper/vg0-swap"], "/home")

      with subtest("LVM layout"):
          lvs = machine.succeed("lvs --noheadings -o lv_name,lv_size --units m --nosuffix vg0")
          sizes = {l.split()[0]: float(l.split()[1]) for l in lvs.strip().splitlines()}
          assert set(sizes) == {"swap", "root", "home"}, sizes
          assert sizes["swap"] == 256 and sizes["root"] == 1024, sizes
          pvs = machine.succeed("pvs --noheadings -o pv_name,vg_name").split()
          assert pvs == ["/dev/mapper/cryptsystem", "vg0"], pvs
          luks_uuid_matches(f"{DISKS}/lvm-on-luks.scm", "/dev/vdb2", "cryptsystem")
    '';
  };

  vm-bios-ext4 = mkTest "bios-ext4" {
    script = ''
      lifecycle("bios-ext4.scm", ["/dev/vdb"],
                {"/": ("/dev/vdb2", "ext4", [])},
                ["/dev/vdb1"], "")

      with subtest("msdos table, labels, large_dir"):
          pt = json.loads(machine.succeed("sfdisk --json /dev/vdb"))["partitiontable"]
          assert pt["label"] == "dos", pt["label"]
          assert len(pt["partitions"]) == 2
          check_label("/dev/vdb1", "swap", "swap")
          check_label("/dev/vdb2", "ext4", "root")
          assert "large_dir" in machine.succeed("dumpe2fs -h /dev/vdb2 2>/dev/null")
    '';
  };

  vm-gpt-bios = mkTest "gpt-bios" {
    script = ''
      lifecycle("gpt-bios.scm", ["/dev/vdb"],
                {"/": ("/dev/vdb2", "ext4", []),
                 "/srv/shared": ("/dev/vdb3", "vfat", []),
                 "/srv/data": ("/dev/vdb4", "xfs", ["noatime"])},
                [], "/srv/data")

      with subtest("bios_grub flag and sizes"):
          pt = json.loads(machine.succeed("sfdisk --json /dev/vdb"))["partitiontable"]
          bios = pt["partitions"][0]
          assert bios["type"] == "21686148-6449-6E6F-744E-656564454649", bios["type"]
          assert bios["size"] * 512 == 1024 * 1024, bios["size"]
          assert pt["partitions"][1]["size"] * 512 == 1500 * 1024 * 1024
          check_label("/dev/vdb3", "vfat", "SHARED")
          check_label("/dev/vdb4", "xfs", "data")
    '';
  };

  vm-two-disks = mkTest "two-disks" {
    disks = 2;
    script = ''
      lifecycle("two-disks.scm", ["/dev/vdb", "/dev/vdc"],
                {"/": ("/dev/mapper/cryptroot", "ext4", []),
                 "/boot/efi": ("/dev/vdb1", "vfat", []),
                 "/srv": ("/dev/mapper/data-srv", "xfs", []),
                 "/var/backup": ("/dev/mapper/data-backup", "btrfs", [])},
                [], "/var/backup")
      with subtest("encrypted shorthand and LVM on a plain partition"):
          check_label("/dev/mapper/cryptroot", "ext4", "root")
          luks_uuid_matches(f"{DISKS}/two-disks.scm", "/dev/vdb2", "cryptroot")
          pvs = machine.succeed("pvs --noheadings -o pv_name,vg_name").split()
          assert pvs == ["/dev/vdc1", "data"], pvs
          pt = json.loads(machine.succeed("sfdisk --json /dev/vdc"))["partitiontable"]
          lvm_type = pt["partitions"][0]["type"]
          assert lvm_type == "E6D6D379-F507-44C2-A23C-238F2A3DF928", lvm_type
    '';
  };

  # Leftovers that destroy has to clear: an md RAID1 across both disks with
  # a file system mounted on it, and an old LVM volume group with active
  # volumes, plus the refusal to touch the disk holding the running root.
  vm-destroy = mkTest "destroy" {
    disks = 2;
    script = ''
      with subtest("refuses the disk holding the running root"):
          out = parti(f"destroy --yes {DISKS}/root-disk.scm", status=1)
          assert "running root file system" in out, out
          machine.succeed("touch /still-alive")

      with subtest("md RAID1 with a mounted file system"):
          machine.succeed(
              "parted --script /dev/vdb -- mklabel gpt mkpart r 1MiB 100%",
              "parted --script /dev/vdc -- mklabel gpt mkpart r 1MiB 100%",
              "udevadm settle",
              "mdadm --create /dev/md0 --run --level=1 --raid-devices=2 --metadata=1.2 /dev/vdb1 /dev/vdc1",
              "mkfs.ext4 -q /dev/md0",
              "mkdir -p /old && mount /dev/md0 /old",
          )
          parti(f"destroy --yes {DISKS}/two-disks.scm")
          machine.fail("test -e /dev/md0")
          machine.fail("mountpoint -q /old")
          check_torn_down(["/dev/vdb", "/dev/vdc"])
          machine.fail("mdadm --examine /dev/vdb1")

      with subtest("old LVM volume group with active volumes and swap"):
          machine.succeed(
              "pvcreate -q /dev/vdb /dev/vdc",
              "vgcreate -q old /dev/vdb /dev/vdc",
              "lvcreate -q -L 512M -n a old",
              "lvcreate -q -L 128M -n s old",
              "mkfs.ext4 -q /dev/old/a && mount /dev/old/a /old",
              "mkswap /dev/old/s && swapon /dev/old/s",
          )
          parti(f"destroy --yes {DISKS}/two-disks.scm")
          machine.fail("mountpoint -q /old")
          check_torn_down(["/dev/vdb", "/dev/vdc"])
          machine.fail("vgs old")

      with subtest("format right after destroy"):
          parti(f"format --yes {DISKS}/two-disks.scm")
          parti(f"mount {DISKS}/two-disks.scm")
          parti(f"unmount {DISKS}/two-disks.scm")
          check_closed()

      with subtest("format --destroy over an open stack"):
          parti(f"mount {DISKS}/two-disks.scm")
          parti(f"format --destroy --yes {DISKS}/two-disks.scm")
          parti(f"mount {DISKS}/two-disks.scm")
          assert "/mnt/srv" in mounts()

      machine.succeed("test -e /still-alive")
    '';
  };
}
