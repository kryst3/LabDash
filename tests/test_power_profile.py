import stat
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import power_profile


class PowerProfileTests(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory()
        root = Path(self.tempdir.name)
        self.profile = root / "platform_profile"
        self.choices = root / "platform_profile_choices"
        self.thermal_dir = root / "thermal_zone0"
        self.thermal_dir.mkdir()
        self.temperature = self.thermal_dir / "temp"
        self.request_dir = root / "requests"
        self.request_dir.mkdir()
        self.state_dir = root / "state"
        self.state_path = self.state_dir / "original-profile"
        self.cpu_state_path = self.state_dir / "original-cpu-max-frequencies"
        self.cpu_cap_path = self.state_dir / "quiet-cpu-max-frequency"
        self.cpufreq_root = root / "cpufreq"
        self.policies = []
        for index in range(2):
            policy = self.cpufreq_root / f"policy{index}"
            policy.mkdir(parents=True)
            (policy / "scaling_min_freq").write_text("1400000", encoding="ascii")
            (policy / "scaling_max_freq").write_text("3500000", encoding="ascii")
            (policy / "scaling_available_frequencies").write_text(
                "1400000 1800000 2500000 3500000",
                encoding="ascii",
            )
            self.policies.append(policy)
        self.profile.write_text("balanced", encoding="ascii")
        self.choices.write_text("low-power balanced performance", encoding="ascii")
        self.temperature.write_text("45000", encoding="ascii")
        self.patches = [
            patch.object(power_profile, "PROFILE_PATH", self.profile),
            patch.object(power_profile, "CHOICES_PATH", self.choices),
            patch.object(power_profile, "STATE_DIR", self.state_dir),
            patch.object(power_profile, "STATE_PATH", self.state_path),
            patch.object(power_profile, "CPU_STATE_PATH", self.cpu_state_path),
            patch.object(power_profile, "CPU_CAP_PATH", self.cpu_cap_path),
            patch.object(power_profile, "CPUFREQ_ROOT", self.cpufreq_root),
            patch.object(power_profile, "REQUEST_PATH", self.request_dir / "request"),
            patch("power_profile.glob.glob", return_value=[str(self.temperature)]),
        ]
        for mocked in self.patches:
            mocked.start()

    def tearDown(self):
        for mocked in reversed(self.patches):
            mocked.stop()
        self.tempdir.cleanup()

    def test_quiet_profile_restores_original_at_70_degrees(self):
        request = self.request_dir / "request"
        request.write_text("quiet", encoding="ascii")

        power_profile.process_request()
        self.assertEqual(self.profile.read_text(encoding="ascii"), "low-power")
        self.assertEqual(self.state_path.read_text(encoding="ascii"), "balanced")

        self.temperature.write_text("70000", encoding="ascii")
        power_profile.thermal_guard()
        self.assertEqual(self.profile.read_text(encoding="ascii"), "balanced")
        self.assertFalse(self.state_path.exists())

    def test_malformed_request_does_not_change_profile(self):
        (self.request_dir / "request").write_text("arbitrary-command", encoding="ascii")

        power_profile.process_request()

        self.assertEqual(self.profile.read_text(encoding="ascii"), "balanced")
        self.assertFalse(self.state_path.exists())

    def test_quiet_request_is_not_applied_at_or_above_thermal_limit(self):
        self.temperature.write_text("70500", encoding="ascii")
        (self.request_dir / "request").write_text("quiet", encoding="ascii")

        power_profile.process_request()

        self.assertEqual(self.profile.read_text(encoding="ascii"), "balanced")
        self.assertFalse(self.state_path.exists())

    def test_request_symlink_is_rejected(self):
        target = self.request_dir / "outside"
        target.write_text("quiet", encoding="ascii")
        (self.request_dir / "request").symlink_to(target)

        power_profile.process_request()

        self.assertEqual(self.profile.read_text(encoding="ascii"), "balanced")
        self.assertFalse((self.request_dir / "request").exists())

    def test_quiet_mode_restores_if_temperature_reading_disappears(self):
        (self.request_dir / "request").write_text("quiet", encoding="ascii")
        power_profile.process_request()

        with patch("power_profile.glob.glob", return_value=[]):
            power_profile.thermal_guard()

        self.assertEqual(self.profile.read_text(encoding="ascii"), "balanced")
        self.assertFalse(self.state_path.exists())

    def test_existing_low_power_profile_restores_to_balanced_at_limit(self):
        self.profile.write_text("low-power", encoding="ascii")
        (self.request_dir / "request").write_text("quiet", encoding="ascii")

        power_profile.process_request()
        self.assertEqual(self.state_path.read_text(encoding="ascii"), "balanced")

        self.temperature.write_text("70000", encoding="ascii")
        power_profile.thermal_guard()
        self.assertEqual(self.profile.read_text(encoding="ascii"), "balanced")
        self.assertFalse(self.state_path.exists())

    def test_cpu_quiet_caps_all_policies_and_restores_original_limits(self):
        self.profile.unlink()
        self.choices.unlink()
        (self.request_dir / "request").write_text("quiet", encoding="ascii")

        power_profile.process_request()

        for policy in self.policies:
            self.assertEqual((policy / "scaling_max_freq").read_text(encoding="ascii").strip(), "1400000")
        self.assertEqual(
            power_profile.cpu_state(),
            {"policy0": 3500000, "policy1": 3500000},
        )
        self.assertEqual(stat.S_IMODE(self.cpu_state_path.stat().st_mode), 0o640)
        self.assertEqual(stat.S_IMODE(self.state_dir.stat().st_mode), 0o750)
        self.assertEqual(self.cpu_state_path.stat().st_gid, self.state_dir.stat().st_gid)

        (self.request_dir / "request").write_text("normal", encoding="ascii")
        power_profile.process_request()

        for policy in self.policies:
            self.assertEqual((policy / "scaling_max_freq").read_text(encoding="ascii").strip(), "3500000")
        self.assertFalse(self.cpu_state_path.exists())

    def test_cpu_quiet_uses_selected_supported_cap(self):
        self.profile.unlink()
        self.choices.unlink()
        self.assertEqual(
            power_profile.supported_cpu_caps(),
            [1400000, 1800000, 2500000, 3500000],
        )
        (self.request_dir / "request").write_text("quiet 1800000", encoding="ascii")

        power_profile.process_request()

        for policy in self.policies:
            self.assertEqual(
                (policy / "scaling_max_freq").read_text(encoding="ascii").strip(),
                "1800000",
            )
        self.assertEqual(power_profile.active_cpu_cap(), 1800000)

        (self.request_dir / "request").write_text("normal", encoding="ascii")
        power_profile.process_request()

        for policy in self.policies:
            self.assertEqual(
                (policy / "scaling_max_freq").read_text(encoding="ascii").strip(),
                "3500000",
            )
        self.assertFalse(self.cpu_state_path.exists())
        self.assertFalse(self.cpu_cap_path.exists())

    def test_cpu_quiet_rejects_unsupported_selected_cap(self):
        self.profile.unlink()
        self.choices.unlink()
        (self.request_dir / "request").write_text("quiet 1600000", encoding="ascii")

        power_profile.process_request()

        for policy in self.policies:
            self.assertEqual(
                (policy / "scaling_max_freq").read_text(encoding="ascii").strip(),
                "3500000",
            )
        self.assertFalse(self.cpu_state_path.exists())

    def test_cpu_frequency_options_require_support_on_every_policy(self):
        (self.policies[1] / "scaling_available_frequencies").write_text(
            "1400000 2500000 3500000",
            encoding="ascii",
        )

        self.assertEqual(
            power_profile.supported_cpu_caps(),
            [1400000, 2500000, 3500000],
        )

    def test_cpu_quiet_restores_original_limits_at_thermal_limit(self):
        self.profile.unlink()
        self.choices.unlink()
        (self.request_dir / "request").write_text("quiet", encoding="ascii")
        power_profile.process_request()

        self.temperature.write_text("70000", encoding="ascii")
        power_profile.thermal_guard()

        for policy in self.policies:
            self.assertEqual((policy / "scaling_max_freq").read_text(encoding="ascii").strip(), "3500000")
        self.assertFalse(self.cpu_state_path.exists())

    def test_cpu_quiet_restores_original_limits_if_temperature_disappears(self):
        self.profile.unlink()
        self.choices.unlink()
        (self.request_dir / "request").write_text("quiet", encoding="ascii")
        power_profile.process_request()

        with patch("power_profile.glob.glob", return_value=[]):
            power_profile.thermal_guard()

        for policy in self.policies:
            self.assertEqual((policy / "scaling_max_freq").read_text(encoding="ascii").strip(), "3500000")
        self.assertFalse(self.cpu_state_path.exists())

    def test_cpu_quiet_is_unavailable_if_minimum_exceeds_cap(self):
        self.profile.unlink()
        self.choices.unlink()
        (self.policies[0] / "scaling_min_freq").write_text("2000000", encoding="ascii")
        (self.request_dir / "request").write_text("quiet", encoding="ascii")

        power_profile.process_request()

        for policy in self.policies:
            self.assertEqual((policy / "scaling_max_freq").read_text(encoding="ascii").strip(), "3500000")
        self.assertFalse(self.cpu_state_path.exists())


if __name__ == "__main__":
    unittest.main()
