"""Exercise the installer's real self-test/firewall blocks with local mocks."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

INSTALLER = Path(__file__).resolve().parents[1] / "install_relay.sh"


class FirewallFallbackTest(unittest.TestCase):
    def run_installer_blocks(self, firewall, check, plain="loopback", consent=True):
        source = INSTALLER.read_text()
        firewall_block = source.split("# --- Firewall ", 1)[1].split("# --- Service ", 1)[0]
        # Skip only the section title, execute the actual production function.
        firewall_block = firewall_block.split("\n", 1)[1]
        self_test = source.split("PLAIN_NONE=0", 1)[1].split('DEFAULT_ADDRESS="$BORROW_ADDRESS"', 1)[0]
        with tempfile.TemporaryDirectory(prefix="m38-installer-") as temp:
            env = dict(os.environ, DATA_DIR=temp, MOCK_FIREWALL=firewall,
                       MOCK_CHECK=check, PLAIN=plain, CONSENT="yes" if consent else "no")
            Path(temp, "relay.conf").write_text("borrow-bind = 0.0.0.0:443\n")
            script = r"""
set -eu
PORT=7667
PORT443=1
BORROWED=1
BORROW_HOST=site.test
DOMAIN=relay.test
say() { :; }
ask() { [ "$CONSENT" = yes ]; }
sleep() { :; }
need() {
  case "$1" in
    ufw) [ "$MOCK_FIREWALL" = ufw ] ;;
    firewall-cmd) [ "$MOCK_FIREWALL" = firewalld ] ;;
    openssl) [ "$MOCK_CHECK" != unavailable ] ;;
    *) return 1 ;;
  esac
}
openssl() {
  if [ "$MOCK_CHECK" = success ]; then printf '%s\n' 'BEGIN CERTIFICATE';
  else return 1; fi
}
as_root() {
  case "$1" in
    ufw)
      if [ "$2" = status ]; then printf '%s\n' 'Status: active';
      else printf '%s\n' "$*" >> "$DATA_DIR/firewall.log"; fi ;;
    firewall-cmd)
      if [ "$2" != --state ]; then printf '%s\n' "$*" >> "$DATA_DIR/firewall.log"; fi ;;
    systemctl) : ;;
    grep|tee) "$@" ;;
    *) printf 'unexpected command: %s\n' "$*" >&2; exit 99 ;;
  esac
}
""" + firewall_block + "\nPLAIN_NONE=0\n" + self_test
            result = subprocess.run(["sh", "-c", script], env=env,
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            log = Path(temp, "firewall.log")
            rules = log.read_text() if log.exists() else ""
            config = Path(temp, "relay.conf").read_text()
            return rules, config

    def test_failed_or_unavailable_443_keeps_public_fallback_reachable(self):
        for firewall in ("ufw", "firewalld"):
            for check in ("failed", "unavailable"):
                with self.subTest(firewall=firewall, check=check):
                    rules, config = self.run_installer_blocks(firewall, check)
                    self.assertIn("7667/tcp", rules)
                    self.assertIn("7667/udp", rules)
                    self.assertIn("443/tcp", rules)
                    self.assertNotIn("plain = loopback", config)

    def test_successful_443_closes_plain_without_opening_it(self):
        for firewall in ("ufw", "firewalld"):
            with self.subTest(firewall=firewall):
                rules, config = self.run_installer_blocks(firewall, "success")
                self.assertNotIn("7667/", rules)
                self.assertIn("443/tcp", rules)
                self.assertIn("plain = loopback", config)

    def test_default_public_and_firewall_consent_remain_compatible(self):
        for firewall in ("ufw", "firewalld"):
            with self.subTest(firewall=firewall):
                rules, config = self.run_installer_blocks(firewall, "unavailable", plain="public")
                self.assertIn("7667/tcp", rules)
                self.assertIn("7667/udp", rules)
                self.assertNotIn("plain = loopback", config)
                rules, _ = self.run_installer_blocks(firewall, "failed", consent=False)
                self.assertEqual(rules, "")


if __name__ == "__main__":
    unittest.main()
