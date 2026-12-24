#!/usr/bin/env python3
"""End-to-end test: install Guix System with parti from the official Guix
installation image, then boot the installed disk and check it.

Run through tests/vm/guix-install.sh, which provides QEMU, OVMF and xorriso.
Needs KVM and network access (guix system init downloads substitutes).

For each scenario in tests/vm/guix/<name>/:
  1. boot the Guix installation ISO in QEMU with an empty virtio disk;
  2. get a root shell on the serial port by typing on the installer's tty3
     (QMP send-key), then drive everything over the serial line;
  3. mount a second CD carrying this checkout and the scenario files, and
     run the README procedure: guix shell ... -- parti install --yes ...;
  4. boot the installed disk alone, unlock LUKS at the GRUB and initrd
     prompts, log in as root and compare mounts and swap with the
     scenario's expectations.

Serial transcripts go to <workdir>/<scenario>/*.log.
"""

import argparse
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time

TOP = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCENARIOS = os.path.join(TOP, "tests", "vm", "guix")
PASSPHRASE = "correct horse battery staple"

# ---------------------------------------------------------------------------
# QEMU plumbing


class Serial:
    """The guest's ttyS0: a reader thread logs everything and keeps a buffer
    that expect() searches."""

    def __init__(self, path, log):
        for _ in range(100):
            try:
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.connect(path)
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise RuntimeError(f"cannot connect to {path}")
        self.log = open(log, "ab", buffering=0)
        self.buf = b""
        self.pos = 0
        self.lock = threading.Condition()
        self.closed = False
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        while True:
            try:
                data = self.sock.recv(4096)
            except OSError:
                data = b""
            with self.lock:
                if not data:
                    self.closed = True
                    self.lock.notify_all()
                    return
                self.log.write(data)
                self.buf += data
                self.lock.notify_all()

    def send(self, text):
        self.sock.sendall(text.encode())

    def expect(self, pattern, timeout):
        """Wait for PATTERN (bytes regex) after the last match; return the match."""
        rx = re.compile(pattern.encode() if isinstance(pattern, str) else pattern)
        deadline = time.time() + timeout
        with self.lock:
            while True:
                m = rx.search(self.buf, self.pos)
                if m:
                    self.pos = m.end()
                    return m
                left = deadline - time.time()
                if left <= 0 or self.closed:
                    tail = self.buf[-2000:].decode(errors="replace")
                    raise TimeoutError(f"waiting for {pattern!r}; last output:\n{tail}")
                self.lock.wait(min(left, 1))

    def skip_to_end(self):
        with self.lock:
            self.pos = len(self.buf)


class QMP:
    KEYS = {" ": "spc", "\n": "ret", "-": "minus", "=": "equal", "/": "slash",
            ".": "dot", ",": "comma", ";": "semicolon", "'": "apostrophe",
            "`": "grave_accent", "[": "bracket_left", "]": "bracket_right",
            "\\": "backslash"}
    SHIFTED = {"!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6",
               "&": "7", "*": "8", "(": "9", ")": "0", "_": "minus",
               "+": "equal", ":": "semicolon", '"': "apostrophe",
               "~": "grave_accent", "{": "bracket_left", "}": "bracket_right",
               "|": "backslash", "<": "comma", ">": "dot", "?": "slash"}

    def __init__(self, path):
        for _ in range(100):
            try:
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.connect(path)
                break
            except OSError:
                time.sleep(0.1)
        self.f = self.sock.makefile("rw")
        self.f.readline()
        self.cmd("qmp_capabilities")

    def cmd(self, execute, **arguments):
        self.f.write(json.dumps({"execute": execute, "arguments": arguments}) + "\n")
        self.f.flush()
        while True:
            reply = json.loads(self.f.readline())
            if "return" in reply or "error" in reply:
                return reply

    def keys(self, *qcodes):
        self.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in qcodes])
        time.sleep(0.03)

    def type(self, text):
        for c in text:
            if c.isalpha() and c.isupper():
                self.keys("shift", c.lower())
            elif c.isalnum():
                self.keys(c)
            elif c in self.KEYS:
                self.keys(self.KEYS[c])
            elif c in self.SHIFTED:
                self.keys("shift", self.SHIFTED[c])
            else:
                raise ValueError(f"cannot type {c!r}")


class VM:
    def __init__(self, workdir, name, firmware, disk, cdroms=(), memory=4096):
        self.dir = workdir
        self.serial_path = os.path.join(workdir, f"{name}.serial")
        self.qmp_path = os.path.join(workdir, f"{name}.qmp")
        for p in (self.serial_path, self.qmp_path):
            if os.path.exists(p):
                os.unlink(p)
        cmd = ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host",
               "-smp", "4", "-m", str(memory), "-display", "none",
               "-vga", "std",
               "-chardev", f"socket,id=ser0,path={self.serial_path},server=on,wait=off",
               "-serial", "chardev:ser0",
               "-qmp", f"unix:{self.qmp_path},server=on,wait=off",
               "-nic", "user,model=virtio-net-pci",
               "-drive", f"file={disk},if=none,id=hd0,format=qcow2,discard=unmap",
               "-device", "virtio-blk-pci,drive=hd0,bootindex=1"]
        if firmware:
            code, vars_ = firmware
            cmd += ["-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={code}",
                    "-drive", f"if=pflash,format=raw,unit=1,file={vars_}"]
        for i, iso in enumerate(cdroms):
            cmd += ["-drive", f"file={iso},if=none,id=cd{i},media=cdrom,readonly=on",
                    "-device", f"ide-cd,drive=cd{i}" + (",bootindex=2" if i == 0 else "")]
        self.proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL,
                                     stdout=open(os.path.join(workdir, f"{name}.qemu.log"), "w"),
                                     stderr=subprocess.STDOUT)
        self.serial = Serial(self.serial_path, os.path.join(workdir, f"{name}.log"))
        self.qmp = QMP(self.qmp_path)

    def wait(self, timeout):
        try:
            return self.proc.wait(timeout)
        except subprocess.TimeoutExpired:
            self.kill()
            raise

    def kill(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()


class Shell:
    """A root shell on the serial line.  Every command ends with a marker
    carrying its exit status."""

    def __init__(self, serial):
        self.serial = serial
        self.n = 0

    def setup(self):
        self.serial.send("stty -echo -onlcr cols 200; export PS1= PS2= TERM=dumb\r")
        time.sleep(1)
        self.run("true")

    def run(self, command, timeout=120, check=True):
        self.n += 1
        tag = f"PARTI{self.n:04d}"
        self.serial.skip_to_end()
        start = len(self.serial.buf)
        self.serial.send(f"{command}; echo {tag}=$?=\r")
        m = self.serial.expect(rf"{tag}=(\d+)=", timeout)
        out = self.serial.buf[start:m.start()].decode(errors="replace")
        status = int(m.group(1))
        if check and status != 0:
            raise AssertionError(f"{command!r} failed with status {status}:\n{out[-3000:]}")
        return status, out


# ---------------------------------------------------------------------------
# Test steps


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def make_payload(workdir, scenario):
    """An ISO with this checkout at /parti and the scenario at /scenario."""
    root = os.path.join(workdir, "payload")
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root)
    files = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard"],
                           cwd=TOP, check=True, capture_output=True, text=True).stdout.split()
    for f in files:
        src = os.path.join(TOP, f)
        if os.path.isfile(src):
            dst = os.path.join(root, "parti", f)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy2(src, dst)
    shutil.copytree(os.path.join(SCENARIOS, scenario), os.path.join(root, "scenario"))
    iso = os.path.join(workdir, "payload.iso")
    subprocess.run(["xorriso", "-as", "mkisofs", "-quiet", "-R", "-V", "PARTI",
                    "-o", iso, root], check=True)
    return iso


def serial_shell_on_installer(vm, timeout=600):
    """Switch the installer's console to tty3 (root after Enter) and start an
    interactive shell on ttyS0 from there."""
    command = ("setsid -c bash --norc --noprofile -i <>/dev/ttyS0 >&0 2>&1 & "
               "sleep 1; echo PARTI-SERIAL-UP >/dev/ttyS0")
    deadline = time.time() + timeout
    time.sleep(40)
    while time.time() < deadline:
        vm.qmp.keys("ctrl", "alt", "f3")
        time.sleep(2)
        vm.qmp.keys("ret")
        time.sleep(6)
        vm.qmp.type(command + "\n")
        try:
            vm.serial.expect("PARTI-SERIAL-UP", 20)
            shell = Shell(vm.serial)
            shell.setup()
            return shell
        except TimeoutError:
            log("serial shell not up yet, retrying")
    raise TimeoutError("could not get a shell on the installer's serial port")


def install(args, scenario, spec, workdir):
    disk = os.path.join(workdir, "disk.qcow2")
    if os.path.exists(disk):
        os.unlink(disk)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", disk, "20G"], check=True)
    firmware = None
    if spec["firmware"] == "efi":
        vars_ = os.path.join(workdir, "OVMF_VARS.fd")
        shutil.copy(args.ovmf_vars, vars_)
        os.chmod(vars_, 0o644)
        firmware = (args.ovmf_code, vars_)
    payload = make_payload(workdir, scenario)

    log(f"{scenario}: booting the installation image")
    vm = VM(workdir, "install", firmware, disk, cdroms=(args.iso, payload))
    try:
        sh = serial_shell_on_installer(vm)
        log(f"{scenario}: shell on the installer's serial port")
        sh.run("mkdir -p /payload && mount -o ro /dev/disk/by-label/PARTI /payload")
        sh.run("printf %s '" + PASSPHRASE + "' > /tmp/parti.key")
        # Network: connman configures the wired interface by DHCP.
        sh.run("for i in $(seq 120); do ip -4 addr | grep -q 'inet 10\\.0\\.2\\.' && break; sleep 1; done; "
               "ip -4 addr | grep 'inet 10\\.0\\.2\\.'", timeout=150)
        sh.run("guix describe; herd status cow-store | head -3", check=False)
        tools = ("guile parted cryptsetup lvm2 btrfs-progs dosfstools e2fsprogs "
                 "xfsprogs util-linux mdadm")
        if os.path.exists(os.path.join(SCENARIOS, scenario, "config.template.scm")):
            log(f"{scenario}: generating config.scm from parti os-config")
            sh.run(f"guix shell {tools} -- /payload/parti/bin/parti os-config "
                   "/payload/scenario/disk.scm > /tmp/fields.scm", timeout=1800)
            sh.run("sed -e '/@PARTI-FIELDS@/{r /tmp/fields.scm' -e 'd}' "
                   "/payload/scenario/config.template.scm > /tmp/config.scm && "
                   "cp /payload/scenario/disk.scm /tmp/disk.scm && cat /tmp/config.scm")
        else:
            sh.run("cp /payload/scenario/config.scm /payload/scenario/disk.scm /tmp/")
        log(f"{scenario}: parti install (destroy, format, mount, guix system init)")
        t0 = time.time()
        status, out = sh.run(
            f"guix shell {tools} -- /payload/parti/bin/parti install --yes "
            "-L /payload/parti/modules /tmp/disk.scm /tmp/config.scm 2>&1 | tail -40; "
            "exit_status=${PIPESTATUS[0]}; (exit $exit_status)",
            timeout=args.install_timeout, check=False)
        log(f"{scenario}: parti install exited with {status} after {int(time.time() - t0)} s")
        if status != 0:
            raise AssertionError(f"parti install failed:\n{out[-4000:]}")
        sh.run("test -f /mnt/etc/config.scm && test -f /mnt/etc/disk.scm")
        sh.run("findmnt -R /mnt; lsblk -f /dev/vda; swapon --show", check=False)
        # Leave the disk clean the way a user would before rebooting.
        # /tmp is hidden by cow-store now; use the copy install made.
        sh.run("cp /mnt/etc/disk.scm /root/disk.scm")
        # cow-store keeps the target busy until reboot; unmount must say so
        # instead of failing halfway.
        status, out = sh.run(f"guix shell {tools} -- /payload/parti/bin/parti unmount "
                             "/root/disk.scm 2>&1", timeout=600, check=False)
        if status != 1 or "reboot instead" not in out:
            raise AssertionError(f"parti unmount under cow-store: status {status}:\n{out}")
        sh.run("findmnt /mnt >/dev/null")
        # Shut down like a user would before booting the new system.
        sh.run("sync")
        vm.serial.send("/run/current-system/profile/sbin/halt\r")
        try:
            vm.wait(180)
        except subprocess.TimeoutExpired:
            log(f"{scenario}: installer did not halt; quitting QEMU after sync")
    finally:
        vm.kill()
    return disk, firmware


def boot(args, scenario, spec, workdir, disk, firmware):
    log(f"{scenario}: booting the installed system")
    vm = VM(workdir, "boot", firmware, disk, memory=2048)
    try:
        for prompt in spec.get("passphrase_prompts", []):
            vm.serial.expect(prompt, 600)
            time.sleep(0.5)
            vm.serial.send(PASSPHRASE + "\r")
            log(f"{scenario}: answered {prompt!r}")
        vm.serial.expect(r"login: ", 900)
        vm.serial.send("root\r")
        m = vm.serial.expect(r"(Password: |# |\$ )", 60)
        if m.group(1) == b"Password: ":
            vm.serial.send("\r")
        time.sleep(3)
        sh = Shell(vm.serial)
        sh.setup()
        log(f"{scenario}: logged in")

        failures = []

        def check(what, ok, detail=""):
            log(f"  {'ok  ' if ok else 'FAIL'} {what}" + (f": {detail}" if detail and not ok else ""))
            if not ok:
                failures.append(what)

        _, out = sh.run("findmnt --json --list -o TARGET,SOURCE,FSTYPE,OPTIONS")
        mounts = {m["target"]: m for m in json.loads(out[out.index("{"):])["filesystems"]}
        for target, (source, fstype, options) in spec["mounts"].items():
            m = mounts.get(target)
            if m is None:
                check(f"{target} mounted", False, "not mounted")
                continue
            opts = m["options"].split(",")
            check(f"{target} on {source} ({fstype})",
                  m["source"].startswith(source) and m["fstype"] == fstype
                  and all(any(o == x or x.startswith(o + ":") for x in opts) for o in options),
                  f"{m['source']} {m['fstype']} {m['options']}")
        _, out = sh.run("swapon --noheadings --raw --show=NAME | xargs -r readlink -f")
        swaps = sorted(out.split())
        _, out = sh.run(" ".join(["readlink -f"] + spec["swaps"]) if spec["swaps"] else "true")
        check("swap", swaps == sorted(out.split()), f"active: {swaps}")
        status, out = sh.run("ls /run/current-system/kernel && test -e /etc/config.scm")
        check("booted a Guix system with /etc/config.scm", status == 0)
        status, _ = sh.run("herd status | grep -q 'user-file-systems'", check=False)
        check("shepherd is running", status == 0)
        for cmd in spec.get("extra_checks", []):
            status, out = sh.run(cmd, check=False, timeout=300)
            check(cmd, status == 0, out[-500:])
        sh.run("cat /proc/cmdline; lsblk -f; findmnt -R /", check=False)
        vm.qmp.cmd("quit")
        vm.wait(60)
        return failures
    finally:
        vm.kill()


SPECS = {
    # UEFI, LUKS2 (PBKDF2) + btrfs subvolumes, swap partition; config.scm
    # uses the (parti guix) API.  GRUB unlocks the root, then the initrd.
    "efi-luks-btrfs": {
        "firmware": "efi",
        "passphrase_prompts": [r"Enter passphrase for", r"[Pp]assphrase for /dev/"],
        "mounts": {"/": ("/dev/mapper/cryptroot", "btrfs", ["subvol=/@root", "compress=zstd"]),
                   "/home": ("/dev/mapper/cryptroot", "btrfs", ["subvol=/@home", "noatime"]),
                   "/boot/efi": ("/dev/vda1", "vfat", [])},
        "swaps": ["/dev/vda2"],
        "extra_checks": ["btrfs subvolume list / | grep -q '@home'"],
    },
    # UEFI, LVM on LUKS; config.scm uses the (parti guix) API.
    "efi-lvm-on-luks": {
        "firmware": "efi",
        "passphrase_prompts": [r"Enter passphrase for", r"[Pp]assphrase for /dev/"],
        "mounts": {"/": ("/dev/mapper/vg0-root", "ext4", []),
                   "/home": ("/dev/mapper/vg0-home", "xfs", []),
                   "/boot/efi": ("/dev/vda1", "vfat", [])},
        "swaps": ["/dev/mapper/vg0-swap"],
    },
    # BIOS, msdos, ext4 + swap; config.scm is a template filled with the
    # output of 'parti os-config'.
    "bios-msdos": {
        "firmware": "bios",
        "mounts": {"/": ("/dev/vda2", "ext4", [])},
        "swaps": ["/dev/vda1"],
    },
    # BIOS, GPT with a bios-boot partition, ext4 root, xfs /home.
    "bios-gpt": {
        "firmware": "bios",
        "mounts": {"/": ("/dev/vda2", "ext4", []),
                   "/home": ("/dev/vda3", "xfs", ["noatime"])},
        "swaps": [],
    },
}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--iso", required=True)
    p.add_argument("--ovmf-code", required=True)
    p.add_argument("--ovmf-vars", required=True)
    p.add_argument("--workdir", required=True)
    p.add_argument("--install-timeout", type=int, default=3 * 3600)
    p.add_argument("--boot-only", action="store_true",
                   help="reuse the installed disk from a previous run")
    p.add_argument("scenarios", nargs="*", default=sorted(SPECS))
    args = p.parse_args()

    results = {}
    for scenario in args.scenarios:
        spec = SPECS[scenario]
        workdir = os.path.join(args.workdir, scenario)
        os.makedirs(workdir, exist_ok=True)
        t0 = time.time()
        try:
            if args.boot_only:
                disk = os.path.join(workdir, "disk.qcow2")
                firmware = ((args.ovmf_code, os.path.join(workdir, "OVMF_VARS.fd"))
                            if spec["firmware"] == "efi" else None)
            else:
                disk, firmware = install(args, scenario, spec, workdir)
            failures = boot(args, scenario, spec, workdir, disk, firmware)
            results[scenario] = "ok" if not failures else "FAIL: " + "; ".join(failures)
        except Exception as e:  # report and go on with the next scenario
            results[scenario] = f"FAIL: {type(e).__name__}: {e}"
        log(f"{scenario}: {results[scenario].splitlines()[0]} ({int(time.time() - t0)} s)")

    print("\nSummary:")
    for s, r in results.items():
        print(f"  {s:20} {r.splitlines()[0]}")
    sys.exit(0 if all(r == "ok" for r in results.values()) else 1)


if __name__ == "__main__":
    main()
