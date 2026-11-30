#!/bin/bash
# Source-only preparation on MacBook. Execute only on the designated Mac mini
# after authorization for this exact login-Keychain identity and codeSign trust.
set -euo pipefail
set +x
exec /usr/bin/python3 - "$@" <<'PY'
import argparse
import os
from pathlib import Path
import re
import secrets
import signal
import shutil
import stat
import subprocess
import sys
import tempfile

NAME = "Claude Tools Local Signing"
SECURITY = "/usr/bin/security"
OPENSSL = "/usr/bin/openssl"
CODESIGN = "/usr/bin/codesign"


class SetupFailure(Exception):
    pass


def safe_system_error(stderr):
    """Recognize a fixed OS-error allowlist; never echo subprocess text."""
    text = (stderr or "").casefold()
    categories = (
        (("user interaction is not allowed", "interaction not allowed", "errsecinteractionnotallowed"),
         "interaction_not_allowed", "系统拒绝当前非交互访问；先核对登录钥匙串与调用会话，不据此认定身份或密码无效。"),
        (("mac verification failed", "mac verify error", "pkcs12 mac"),
         "pkcs12_mac_verification", "P12 完整性校验失败；先核对临时封装的格式和密码传递，不能据此认定用户登录密码错误。"),
        (("unknown format in import", "unsupported format", "unable to decode", "unknown blob type", "unsupported algorithm"),
         "import_format", "导入格式、编码或算法未被接受；先核对系统 OpenSSL 与 security 支持的 P12 格式。"),
        (("already exists", "duplicate item", "errsecduplicateitem"),
         "duplicate_item", "目标项可能已存在；先核对固定名称的身份与证书残留，不重复导入。"),
        (("specified keychain could not be found", "no keychain is available", "keychain is not available", "invalid keychain", "errsecnotavailable"),
         "keychain_unavailable", "登录钥匙串不可用或无法定位；先核对当前用户与该钥匙串状态。"),
        (("user name or passphrase you entered is not correct", "incorrect password", "wrong password", "authentication failed", "authorization failed", "errsecauthfailed"),
         "authentication_failed", "系统报告认证或口令校验失败；按发生阶段核对调用参数和钥匙串访问，脚本不会自动解锁。"),
        (("user canceled", "user cancelled", "errsecusercanceled"),
         "user_canceled", "系统授权操作被取消；先检查是否已有部分导入结果。"),
        (("one or more parameters", "invalid parameter", "errsecparam"),
         "invalid_parameter", "系统拒绝调用参数；需核对本阶段的格式和参数支持。"),
        (("permission denied", "access denied", "operation not permitted"),
         "access_denied", "系统拒绝访问；先核对当前用户、文件权限与授权范围。"),
        (("specified item could not be found", "item not found", "errsecitemnotfound"),
         "item_not_found", "系统未找到所需钥匙串项；先核对固定身份是否存在及导入状态。"),
    )
    for patterns, code, explanation in categories:
        if any(pattern in text for pattern in patterns):
            return code, explanation
    return "unclassified_system_error", "错误不在安全分类表内；需继续定点诊断，脚本不输出原始错误、参数或密码。"


def run(arguments, description, *, timeout=20, accepted=(0,)):
    # Never include argv, key material, P12 passwords, or raw subprocess output
    # in an error. security import receives a transient password argument.
    try:
        result = subprocess.run(arguments, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise SetupFailure(description + f"超时（code=command_timeout，limit={timeout}s）。先核对该阶段是否留下固定身份的部分结果；未据此断言必须进行本机交互。") from None
    except OSError as error:
        number = error.errno if isinstance(error.errno, int) else "unknown"
        raise SetupFailure(description + f"无法执行（code=launch_failed，errno={number}）。请核对 Mac mini 上的系统工具。") from None
    if result.returncode not in accepted:
        code, explanation = safe_system_error(result.stderr)
        raise SetupFailure(description + f"失败（exit={result.returncode}，code={code}）。" + explanation)
    return result


def exact_identities(output):
    matches = set()
    for line in output.splitlines():
        match = re.match(r'^\s*\d+\)\s*([0-9A-Fa-f]{40})\s+"([^"]+)"(?:\s+.*)?$', line)
        if match and match.group(2) == NAME:
            matches.add(match.group(1).upper())
    return matches


def check_private_key_access(fingerprint, directory):
    # Sign only a private copy of a system executable. Do not sign, replace,
    # launch, or inspect the user's Claude or any existing application.
    probe = directory / "signing-probe"
    shutil.copyfile("/usr/bin/true", probe)
    probe.chmod(0o700)
    run([CODESIGN, "--force", "--sign", fingerprint, "--timestamp=none", str(probe)],
        "使用本地身份签署隔离验证副本", timeout=180)
    run([CODESIGN, "--verify", "--strict", str(probe)], "验证隔离副本签名")


def validate_recovery_certificate(details, fingerprint):
    """Require the public certificate shape created by this helper, not TLS/CA."""
    found = re.search(r"SHA1 Fingerprint\s*=\s*([0-9A-Fa-f:]+)", details, re.IGNORECASE)
    if not found or found.group(1).replace(":", "").upper() != fingerprint:
        raise SetupFailure("公有证书指纹与显式指定值不一致；不会设置任何信任。")
    for kind in ("subject", "issuer"):
        match = re.search(r"^" + kind + r"\s*=\s*(.+)$", details, re.MULTILINE | re.IGNORECASE)
        if not match or match.group(1).strip() != "CN=" + NAME:
            raise SetupFailure("证书主体或签发者不是固定的本地自签名称；不会设置任何信任。")
    if not re.search(r"Public Key Algorithm:\s*rsaEncryption\s*$", details, re.MULTILINE):
        raise SetupFailure("恢复只支持脚本预期的 RSA 代码签名证书。")
    if not re.search(r"(?:RSA )?Public-Key:\s*\(2048 bit\)", details):
        raise SetupFailure("现存证书的 RSA 密钥规格不符合本脚本的 2048 位预期。")
    expected = (("Basic Constraints", "CA:FALSE"), ("Key Usage", "Digital Signature"),
                ("Extended Key Usage", "Code Signing"))
    for extension, value in expected:
        match = re.search(r"X509v3 " + extension + r":\s*critical\s*\n\s*([^\n]+)", details)
        if not match or match.group(1).strip() != value:
            raise SetupFailure("现存证书的 KU/EKU 或 CA 限制不符合仅代码签名用途；不会设置任何信任。")


def complete_trust(fingerprint, keychain, verify_openssl=OPENSSL):
    if not Path(verify_openssl).is_absolute() or not os.access(verify_openssl, os.X_OK):
        raise SetupFailure("公有证书验证工具必须是显式的可执行绝对路径。")
    if not re.fullmatch(r"[0-9A-Fa-f]{40}", fingerprint):
        raise SetupFailure("--complete-trust 必须提供完整的 40 位 SHA-1，不接受名称或自动选择。")
    fingerprint = fingerprint.upper()
    identities = exact_identities(run([SECURITY, "find-identity", "-p", "codesigning", str(keychain)],
                                      "核对待恢复固定身份").stdout)
    if identities != {fingerprint}:
        raise SetupFailure("固定名称没有唯一匹配的现存身份，或其指纹不同；不生成、导入或删除任何身份。")
    public_pem = run([SECURITY, "find-certificate", "-c", NAME, "-p", str(keychain)],
                     "读取该固定身份的公有证书").stdout.strip()
    if not re.fullmatch(r"-----BEGIN CERTIFICATE-----\s+[A-Za-z0-9+/=\s]+-----END CERTIFICATE-----", public_pem):
        raise SetupFailure("未返回唯一 PEM 公有证书；不会继续恢复。")
    with tempfile.TemporaryDirectory(prefix="claude-tools-signing-trust-") as temp:
        directory = Path(temp); directory.chmod(0o700)
        certificate = directory / "existing-public-certificate.pem"
        certificate.write_text(public_pem + "\n"); certificate.chmod(0o600)
        details = run([OPENSSL, "x509", "-in", str(certificate), "-noout", "-fingerprint", "-sha1",
                       "-subject", "-issuer", "-nameopt", "RFC2253", "-text"], "核验现存公有证书用途").stdout
        validate_recovery_certificate(details, fingerprint)
        run([OPENSSL, "x509", "-in", str(certificate), "-noout", "-checkend", "0"], "核验现存证书有效期")
        run([verify_openssl, "verify", "-check_ss_sig", "-CAfile", str(certificate), str(certificate)],
            "验证现存证书自签名")
        print("已核验指定公有证书；即将仅补充其 codeSign 用途信任。", flush=True)
        print("若 Mac mini 显示系统授权窗口，请在 120 秒内确认；不会导出私钥或更改私钥 ACL。", flush=True)
        run([SECURITY, "add-trusted-cert", "-r", "trustRoot", "-p", "codeSign",
             "-k", str(keychain), str(certificate)], "补齐指定证书的 codeSign 信任", timeout=120)
        valid = exact_identities(run([SECURITY, "find-identity", "-v", "-p", "codesigning", str(keychain)],
                                     "核验恢复后的固定身份").stdout)
        if valid != {fingerprint}:
            raise SetupFailure("指定身份尚未达到唯一有效状态；不会重新导入、删除或重设访问控制。")
        check_private_key_access(fingerprint, directory)
    print("已完成现存身份信任：" + NAME)
    print("SHA-1：" + fingerprint)
    print("仅补充该公有证书的 codeSign 信任；未重新生成身份、导出私钥、删除条目或修改私钥 ACL。")


def main():
    parser = argparse.ArgumentParser(description="Create or reuse only 'Claude Tools Local Signing' on the designated Mac mini.")
    parser.add_argument("--on-test-mac", action="store_true", help="Confirm execution is on the designated Mac mini, not the MacBook")
    parser.add_argument("--complete-trust", metavar="SHA1", help="Complete only codeSign trust for the exact existing fixed-name public certificate")
    parser.add_argument("--verify-openssl", default=OPENSSL, metavar="ABSOLUTE_PATH", help="Recovery self-signature verifier only; generation, P12 and x509 parsing keep /usr/bin/openssl")
    args = parser.parse_args()
    if sys.platform != "darwin" or not args.on_test_mac or os.geteuid() == 0:
        parser.error("Run as the Mac mini login user with --on-test-mac; never as root or on the MacBook.")
    def interrupted(_signum, _frame):
        raise SetupFailure("操作已中断；临时资料将清理。若已导入身份，请先检查当前状态。")
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    os.umask(0o077)
    keychain = Path.home() / "Library/Keychains/login.keychain-db"
    try:
        info = keychain.lstat()
    except OSError:
        raise SetupFailure("找不到当前 Mac mini 用户的登录钥匙串；不会自动创建、切换或解锁钥匙串。") from None
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
        raise SetupFailure("登录钥匙串必须是当前用户所有的实际文件；不会跟随替代链接。")

    if args.complete_trust:
        complete_trust(args.complete_trust, keychain, args.verify_openssl)
        return
    if args.verify_openssl != OPENSSL:
        parser.error("--verify-openssl is only valid with --complete-trust.")

    valid = exact_identities(run([SECURITY, "find-identity", "-v", "-p", "codesigning", str(keychain)],
                                 "查询固定签名身份").stdout)
    if len(valid) > 1:
        raise SetupFailure("存在多个同名有效身份；请先在 Mac mini 本机确认，脚本不会任选或删除。")
    if valid:
        fingerprint = next(iter(valid))
        with tempfile.TemporaryDirectory(prefix="claude-tools-signing-check-") as temp:
            directory = Path(temp); directory.chmod(0o700)
            check_private_key_access(fingerprint, directory)
        print("已复用：" + NAME)
        print("SHA-1：" + fingerprint)
        print("隔离签名验证通过；未改变已有身份、信任或私钥访问控制。")
        return

    # Existing but invalid identities or certificate-only remnants need review;
    # never create a duplicate because a Keychain is locked or trust is missing.
    existing = exact_identities(run([SECURITY, "find-identity", "-p", "codesigning", str(keychain)],
                                    "检查同名身份残留").stdout)
    if existing:
        raise SetupFailure("同名身份已存在但当前不可用。请检查有效期、私钥访问或信任；不会重新创建或修改它。")
    certificate = run([SECURITY, "find-certificate", "-c", NAME, str(keychain)],
                      "检查同名证书残留", accepted=(0, 44))
    if certificate.returncode == 0:
        raise SetupFailure("已发现同名证书。请先检查是否有对应私钥或未完成的导入；不会追加重复身份。")

    with tempfile.TemporaryDirectory(prefix="claude-tools-signing-new-") as temp:
        directory = Path(temp); directory.chmod(0o700)
        private_key = directory / "private.pem"
        certificate = directory / "certificate.pem"
        password_file = directory / "p12-password"
        p12 = directory / "identity.p12"
        config = directory / "openssl.cnf"
        password = secrets.token_urlsafe(32)
        password_file.write_text(password + "\n"); password_file.chmod(0o600)
        config.write_text("""[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = Claude Tools Local Signing
[signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
""")
        config.chmod(0o600)
        # Use a config file rather than -addext/-legacy so the system LibreSSL
        # toolchain can perform the same bounded local self-signing operation.
        run([OPENSSL, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650",
             "-config", str(config), "-keyout", str(private_key), "-out", str(certificate)],
            "生成本地代码签名证书", timeout=30)
        private_key.chmod(0o600); certificate.chmod(0o600)
        run([OPENSSL, "pkcs12", "-export", "-inkey", str(private_key), "-in", str(certificate),
             "-out", str(p12), "-passout", "file:" + str(password_file)], "封装新建本地身份")
        p12.chmod(0o600)
        # Restrict the newly imported private key to Apple's codesign tool.
        # No -A, no broad partition-list update, and no existing-key export.
        run([SECURITY, "import", str(p12), "-k", str(keychain), "-P", password,
             "-T", CODESIGN], "导入新建身份到登录钥匙串", timeout=30)
        # User trust domain, code-signing policy only. Never use -d, System
        # keychain, ssl/basic policies, or a global trust-setting import.
        run([SECURITY, "add-trusted-cert", "-r", "trustRoot", "-p", "codeSign",
             "-k", str(keychain), str(certificate)], "设置该证书的 codeSign 用途信任", timeout=30)
        valid = exact_identities(run([SECURITY, "find-identity", "-v", "-p", "codesigning", str(keychain)],
                                     "核验新建签名身份").stdout)
        if len(valid) != 1:
            raise SetupFailure("新身份未达到唯一且可用的状态。请在 Mac mini 本机检查；不会回退或自动删除部分已导入的身份。")
        fingerprint = next(iter(valid))
        check_private_key_access(fingerprint, directory)
    print("已创建：" + NAME)
    print("SHA-1：" + fingerprint)
    print("仅登录钥匙串中的新身份、该证书的 codeSign 信任和新私钥的 codesign 访问已设置。")
    print("未更改 TLS 信任、全钥匙串 ACL、系统钥匙串或任何 Claude 安装；临时私钥和 P12 已清理。")


try:
    main()
except SetupFailure as error:
    print("未完成：" + str(error), file=sys.stderr)
    print("若操作在导入之后失败，该固定身份可能已部分创建；先检查当前状态，不要盲目重复导入。", file=sys.stderr)
    sys.exit(1)
PY
