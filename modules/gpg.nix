{ lib, pkgs, ... }:
let
  # macOS 上包装 pinentry-mac：仅在未发生错误、非修改 PIN/PUK 且明确匹配已配置的 YubiKey (Air: 22678265 / Mini: 23541421) 时，
  # 尝试从 macOS 登录钥匙串读取 PIN；其余场景或出错重试时立即回退到 pinentry-mac 图形弹窗。
  darwinPinentry = pkgs.writeScriptBin "pinentry-yubikey" ''
    #!${pkgs.python3}/bin/python3
    import os
    import re
    import subprocess
    import sys

    FALLBACK = "${pkgs.pinentry_mac}/bin/pinentry-mac"
    SERVICE = "yubikey-openpgp-pin"
    SERIALS = ("22678265", "23541421")


    def send(line: str) -> None:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


    def assuan_escape(val: str) -> str:
        return val.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


    def assuan_unescape(val: str) -> str:
        return re.sub(r"%([0-9A-Fa-f]{2})", lambda m: chr(int(m.group(1), 16)), val)


    def read_keychain_pin(serial: str) -> str | None:
        try:
            res = subprocess.run(
                [
                    "/usr/bin/security",
                    "find-generic-password",
                    "-s",
                    SERVICE,
                    "-a",
                    serial,
                    "-w",
                ],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
        except Exception:
            return None
        if res.returncode != 0:
            return None
        pin = res.stdout.rstrip("\r\n")
        return pin if pin else None


    def matched_serials(desc: str, has_error: bool, has_repeat: bool) -> list[str]:
        if has_error or has_repeat:
            return []
        plain = assuan_unescape(desc)
        lower = plain.lower()
        if any(bad in lower for bad in ("puk", "new pin", "reset code", "passphrase")):
            return []
        norm = plain.replace(" ", "").replace("_", "")
        for serial in SERIALS:
            if serial in norm:
                return [serial]
        if re.search(r"(?:number|serial)\s*:", lower):
            return []
        if "pin" in lower:
            return list(SERIALS)
        return []


    def find_pin(desc: str, has_error: bool, has_repeat: bool) -> str | None:
        for serial in matched_serials(desc, has_error, has_repeat):
            pin = read_keychain_pin(serial)
            if pin is not None:
                return pin
        return None


    def relay_response(proc: subprocess.Popen) -> str:
        while True:
            line = proc.stdout.readline()
            if not line:
                return "ERR 83886179 EOF"
            sys.stdout.write(line)
            sys.stdout.flush()
            stripped = line.rstrip("\r\n")
            if (
                stripped == "OK"
                or stripped.startswith("OK ")
                or stripped == "ERR"
                or stripped.startswith("ERR ")
            ):
                return stripped


    def spawn_fallback(options: list[str], prompt_cmds: list[str]) -> subprocess.Popen:
        proc = subprocess.Popen(
            [FALLBACK, *sys.argv[1:]],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        greeting = proc.stdout.readline()
        if not greeting:
            raise RuntimeError("pinentry-mac failed to start")
        for cmd in [*options, *prompt_cmds]:
            proc.stdin.write(cmd + "\n")
            proc.stdin.flush()
            while True:
                resp = proc.stdout.readline()
                if not resp:
                    break
                s = resp.rstrip("\r\n")
                if s == "OK" or s.startswith("OK ") or s == "ERR" or s.startswith("ERR "):
                    break
        return proc


    def main() -> int:
        send("OK Pleased to meet you")
        options: list[str] = []
        prompt_cmds: list[str] = []
        desc = ""
        has_error = False
        has_repeat = False
        fallback: subprocess.Popen | None = None

        for raw in sys.stdin:
            line = raw.rstrip("\r\n")
            if not line or line.startswith("#"):
                continue
            if fallback is not None:
                fallback.stdin.write(line + "\n")
                fallback.stdin.flush()
                relay_response(fallback)
                if line.upper() == "BYE":
                    break
                continue

            cmd = line.split(" ", 1)[0].upper()
            arg = line.split(" ", 1)[1] if " " in line else ""

            if cmd == "BYE":
                send("OK closing connection")
                break
            if cmd == "NOP":
                send("OK")
            elif cmd == "RESET":
                prompt_cmds.clear()
                desc = ""
                has_error = False
                has_repeat = False
                send("OK")
            elif cmd == "OPTION":
                options.append(line)
                send("OK")
            elif cmd in {
                "SETDESC",
                "SETPROMPT",
                "SETTITLE",
                "SETKEYINFO",
                "SETOK",
                "SETCANCEL",
                "SETNOTOK",
                "SETQUALITYBAR",
                "SETQUALITYBAR_TT",
                "SETGENPIN",
                "SETGENPIN_TT",
                "SETTIMEOUT",
                "SETERROR",
                "SETREPEAT",
                "SETREPEATERROR",
                "SETREPEATOK",
            }:
                prompt_cmds.append(line)
                if cmd == "SETDESC":
                    desc = arg
                elif cmd == "SETERROR":
                    has_error = True
                elif cmd in {"SETREPEAT", "SETREPEATERROR"}:
                    has_repeat = True
                send("OK")
            elif cmd == "GETPIN":
                pin = find_pin(desc, has_error, has_repeat)
                if pin is not None:
                    send("D " + assuan_escape(pin))
                    send("OK")
                    prompt_cmds.clear()
                    desc = ""
                    has_error = False
                    has_repeat = False
                else:
                    fallback = spawn_fallback(options, prompt_cmds)
                    fallback.stdin.write(line + "\n")
                    fallback.stdin.flush()
                    relay_response(fallback)
                    prompt_cmds.clear()
                    desc = ""
                    has_error = False
                    has_repeat = False
            elif cmd == "GETINFO":
                info = arg.strip().lower()
                if info == "pid":
                    send(f"D {os.getpid()}")
                    send("OK")
                elif info == "version":
                    send("D 1.1.1")
                    send("OK")
                elif info == "flavor":
                    send("D mac")
                    send("OK")
                elif info == "ttyinfo":
                    send(f"D - - - - {os.getuid()}/{os.getgid()} 0")
                    send("OK")
                else:
                    send("ERR 83886360 IPC parameter error <Pinentry>")
            else:
                fallback = spawn_fallback(options, prompt_cmds)
                fallback.stdin.write(line + "\n")
                fallback.stdin.flush()
                relay_response(fallback)
                prompt_cmds.clear()
                desc = ""
                has_error = False
                has_repeat = False

        if fallback is not None:
            fallback.wait()
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';

  pinentryProgram =
    if pkgs.stdenv.hostPlatform.isDarwin then
      "${darwinPinentry}/bin/pinentry-yubikey"
    else
      "${pkgs.pinentry-curses}/bin/pinentry-curses";
in
{
  # 原生 GnuPG + YubiKey 配置：
  # 使用 pkgs.gnupg 直接管理 OpenPGP 智能卡 (scdaemon) 与 gpg-agent SSH 支持。

  programs.gpg = {
    enable = true;
    package = pkgs.gnupg;
    settings = {
      keyserver = "hkps://keys.openpgp.org";
    };
  };

  home.file = {
    ".gnupg/gpg-agent.conf".text = ''
      enable-ssh-support
      pinentry-program ${pinentryProgram}
      default-cache-ttl 259200
      max-cache-ttl 259200
      default-cache-ttl-ssh 259200
      max-cache-ttl-ssh 259200
      allow-loopback-pinentry
      allow-preset-passphrase
      no-grab
    '';

    # GPG 认证子密钥 (Authentication Subkey, 0xD1BD7FEB1E62D0BD) 的 Keygrip（仅作 SSH 身份索引，不含私钥）
    ".gnupg/sshcontrol".text = ''
      0CD70746D39E7EB768809F7FC52156029E11FD1A
    '';
  }
  // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
    ".gnupg/scdaemon.conf".text = ''
      # Use macOS native smartcard services
      disable-ccid
    '';
  };
}
