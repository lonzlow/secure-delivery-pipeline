"""Gate scenarios: the Checkov gate must fail an unsafe bucket and pass the real infra."""
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).parent / "fixtures"

pytestmark = pytest.mark.skipif(
    subprocess.run([sys.executable, "-m", "checkov.main", "--version"], capture_output=True).returncode != 0,
    reason="checkov is not installed",
)


def checkov(directory):
    return subprocess.run(
        [sys.executable, "-m", "checkov.main", "-d", str(directory), "--framework", "terraform", "--quiet", "--compact"],
        capture_output=True, text=True,
    )


def test_unsafe_bucket_is_blocked(tmp_path):
    shutil.copy(FIXTURES / "unsafe_bucket.tf", tmp_path / "main.tf")
    result = checkov(tmp_path)
    assert result.returncode == 1, result.stdout + result.stderr


def test_real_infra_passes():
    result = checkov(ROOT / "infra")
    assert result.returncode == 0, result.stdout + result.stderr
