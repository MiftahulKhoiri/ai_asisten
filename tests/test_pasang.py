"""Pengujian install.sh, uninstall.sh, dan mode baru deploy/pasang-layanan.sh.

Skrip disalin ke folder proyek sementara dan HOME diarahkan ke folder sementara, jadi tidak ada
paket, layanan, model, atau data asli yang tersentuh. systemctl/loginctl diganti program palsu.
"""
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASH = shutil.which("bash")
BISA = bool(BASH) and sys.platform.startswith("linux") and os.geteuid() != 0

CTL_PALSU = """#!/bin/sh
echo "$(basename "$0") $*" >> "{log}"
case "$*" in
  *show-user*) echo "{linger}" ;;
esac
exit 0
"""


@unittest.skipUnless(BISA, "butuh bash di Linux dan bukan root")
class DasarPasang(unittest.TestCase):
    LINGER = "no"

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.proj = self.home / "ai_asisten"
        (self.proj / "deploy").mkdir(parents=True)
        for f in ("install.sh", "uninstall.sh", "start.sh", "llama_server.sh"):
            shutil.copy2(ROOT / f, self.proj / f)
        for f in (ROOT / "deploy").iterdir():
            shutil.copy2(f, self.proj / "deploy" / f.name)
        (self.proj / "asisten.py").write_text("import time\ntime.sleep(60)\n")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.log = self.tmp / "panggilan.txt"
        for nama in ("systemctl", "loginctl"):
            p = self.bin / nama
            p.write_text(CTL_PALSU.format(log=self.log, linger=self.LINGER))
            p.chmod(0o755)
        self.llama = self.tmp / "llama-server"
        self.llama.write_text("#!/bin/sh\nexit 0\n")
        self.llama.chmod(0o755)
        self.unit_dir = self.home / ".config" / "systemd" / "user"
        self.berkas_catatan = self.home / ".config" / "ai_asisten.pasang"
        self.proses = []

    def tearDown(self):
        for p in self.proses:
            if p.poll() is None:
                p.kill()
                p.wait()
        self._tmp.cleanup()

    def env(self, **tambahan):
        e = {k: v for k, v in os.environ.items()
             if not k.startswith(("LLAMA_", "ASISTEN_", "SYSTEMD_")) and k not in ("PREFIX", "TERMUX_VERSION")}
        e.update(HOME=str(self.home), PATH=f"{self.bin}:{e.get('PATH', '/usr/bin:/bin')}",
                 SYSTEMCTL=str(self.bin / "systemctl"), LOGINCTL=str(self.bin / "loginctl"),
                 ASISTEN_PLATFORM="linux")
        e.update(tambahan)
        return e

    def jalan(self, skrip, *arg, masukan=None, **env):
        return subprocess.run([BASH, str(self.proj / skrip), *arg], capture_output=True, text=True,
                              env=self.env(**env), input=masukan if masukan is not None else "",
                              timeout=120)

    def pasang(self, *arg, **env):
        return self.jalan("install.sh", "--ya", "--tanpa-paket", *arg, **env)

    def hapus(self, *arg, **env):
        return self.jalan("uninstall.sh", *arg, **env)

    def panggilan(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def catatan(self):
        if not self.berkas_catatan.exists():
            return {}
        return dict(baris.split("=", 1) for baris in self.berkas_catatan.read_text().splitlines() if "=" in baris)

    def ok(self, r):
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class TestInstall(DasarPasang):
    def test_bantuan_dan_opsi_salah(self):
        r = self.jalan("install.sh", "--help")
        self.ok(r)
        self.assertIn("--web-saja", r.stdout)
        self.assertNotIn("set -eu", r.stdout)
        r = self.jalan("install.sh", "--aneh")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("opsi tidak dikenal", r.stderr)
        r = self.jalan("install.sh", "--llama-url")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("butuh nilai", r.stderr)
        r = self.jalan("install.sh", "--web-saja", "--llama-url", "192.168.1.2:8080")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("http://", r.stderr)

    def test_uji_kering_lengkap_tidak_mengubah_apa_pun(self):
        r = self.pasang("--uji-kering", LLAMA_SRC=str(self.home / "llama.cpp"))
        self.ok(r)
        self.assertIn("+ git clone --depth 1 https://github.com/ggml-org/llama.cpp", r.stdout)
        self.assertIn("--target llama-server", r.stdout)
        self.assertIn("Qwen_Qwen3-1.7B-Q4_K_M.gguf", r.stdout)
        self.assertIn("deploy/pasang-layanan.sh", r.stdout)
        self.assertFalse((self.home / "llama.cpp").exists())
        self.assertFalse((self.home / "models").exists())
        self.assertFalse(self.berkas_catatan.exists())
        self.assertFalse(self.unit_dir.exists())

    def test_web_saja_memasang_layanan_tanpa_llama(self):
        r = self.pasang("--web-saja", "--llama-url", "http://192.168.1.20:8080")
        self.ok(r)
        self.assertNotIn("git clone", r.stdout)
        unit = (self.unit_dir / "ai-asisten.service").read_text()
        self.assertIn("Environment=LLAMA_BASE_URL=http://192.168.1.20:8080", unit)
        self.assertNotIn("llama-server.service", unit)
        self.assertFalse((self.unit_dir / "llama-server.service").exists())
        self.assertIn("systemctl --user enable --now ai-asisten.service", self.panggilan())
        c = self.catatan()
        self.assertEqual(c["MODE"], "web")
        self.assertEqual(c["LAYANAN"], "web")
        self.assertEqual(c["LINGER_DIAKTIFKAN"], "1")
        self.assertTrue(os.access(self.proj / "uninstall.sh", os.X_OK))

    def test_llama_saja_terbuka_ke_jaringan(self):
        (self.home / "models").mkdir()
        (self.home / "models" / "a.gguf").write_bytes(b"x")
        r = self.pasang("--llama-saja", LLAMA_BIN=str(self.llama))
        self.ok(r)
        self.assertIn("sudah ada model", r.stdout)
        unit = (self.unit_dir / "llama-server.service").read_text()
        self.assertIn(f"ExecStart={self.llama} --models-dir {self.home}/models --host 0.0.0.0 --port 8080", unit)
        self.assertFalse((self.unit_dir / "ai-asisten.service").exists())
        self.assertIn("tanpa API key", r.stderr)

    def test_model_diunduh_dicatat(self):
        sumber = self.tmp / "kecil.gguf"
        sumber.write_bytes(b"GGUF")
        wget = self.bin / "wget"   # wget palsu: salin berkas lokal ke tujuan -O
        wget.write_text('#!/bin/sh\nwhile [ $# -gt 1 ]; do [ "$1" = -O ] && o="$2"; shift; done\ncp "${1#file://}" "$o"\n')
        wget.chmod(0o755)
        r = self.pasang("--tanpa-layanan", "--model", f"file://{sumber}", LLAMA_BIN=str(self.llama))
        self.ok(r)
        model = self.home / "models" / "kecil.gguf"
        self.assertEqual(model.read_bytes(), b"GGUF")
        self.assertEqual(self.catatan()["MODEL_DIUNDUH"], str(model))
        r = self.pasang("--tanpa-layanan", "--model", f"file://{sumber}", LLAMA_BIN=str(self.llama))
        self.ok(r)
        self.assertIn("model sudah ada", r.stdout)
        self.assertEqual(self.catatan()["MODEL_DIUNDUH"], str(model))

    def test_model_bukan_gguf_ditolak(self):
        r = self.pasang("--tanpa-layanan", "--model", "https://contoh.id/x.bin", LLAMA_BIN=str(self.llama))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(".gguf", r.stderr)

    def test_termux_membuat_skrip_boot(self):
        r = self.pasang("--web-saja", "--llama-url", "http://10.0.0.2:8080",
                        ASISTEN_PLATFORM="termux", PREFIX="/data/data/com.termux/files/usr")
        self.ok(r)
        boot = self.home / ".termux" / "boot" / "ai_asisten.sh"
        isi = boot.read_text()
        self.assertTrue(isi.startswith("#!/data/data/com.termux/files/usr/bin/sh"))
        self.assertIn("./start.sh --tanpa-llama --tanpa-warna", isi)
        self.assertIn("export LLAMA_BASE_URL=http://10.0.0.2:8080", isi)
        self.assertTrue(os.access(boot, os.X_OK))
        self.assertEqual(self.panggilan(), [])            # tidak menyentuh systemd
        r = self.hapus("--ya")
        self.ok(r)
        self.assertFalse(boot.exists())

    def test_tanpa_terminal_bawaan_tetap_memasang(self):
        r = self.jalan("install.sh", "--tanpa-paket", "--web-saja")   # tanpa --ya, stdin bukan terminal
        self.ok(r)
        self.assertTrue((self.unit_dir / "ai-asisten.service").exists())


class TestUninstall(DasarPasang):
    def isi_data(self):
        (self.proj / ".token").write_text("rahasia")
        (self.proj / "pengaturan.json").write_text("{}")
        (self.proj / "riwayat").mkdir()
        (self.proj / "riwayat" / "a.json").write_text("[]")
        (self.proj / "prompt").mkdir()
        (self.proj / "aksi.log").write_text("x")
        (self.proj / "aksi.log.1").write_text("x")
        (self.home / ".config").mkdir(exist_ok=True)
        (self.home / ".config" / "ai_asisten.env").write_text("A=1\n")

    def test_tanpa_terminal_dan_tanpa_ya_dibatalkan(self):
        self.pasang("--web-saja")
        self.isi_data()
        r = self.hapus("--semua")
        self.ok(r)
        self.assertIn("dibatalkan", r.stdout)
        self.assertTrue((self.unit_dir / "ai-asisten.service").exists())
        self.assertTrue((self.proj / ".token").exists())

    def test_tingkat_dasar_hanya_layanan(self):
        self.ok(self.pasang("--web-saja"))
        self.isi_data()
        r = self.hapus("--ya")
        self.ok(r)
        self.assertFalse((self.unit_dir / "ai-asisten.service").exists())
        self.assertIn("loginctl disable-linger", " ".join(self.panggilan()))
        self.assertTrue((self.proj / ".token").exists())
        self.assertTrue((self.proj / "riwayat" / "a.json").exists())
        self.assertNotIn("LINGER_DIAKTIFKAN", self.catatan())

    def test_data_dicadangkan_lalu_dihapus(self):
        self.isi_data()
        r = self.hapus("--data", "--ya")
        self.ok(r)
        for nama in (".token", "pengaturan.json", "riwayat", "prompt", "aksi.log", "aksi.log.1"):
            self.assertFalse((self.proj / nama).exists(), nama)
        self.assertFalse((self.home / ".config" / "ai_asisten.env").exists())
        for nama in ("install.sh", "uninstall.sh", "asisten.py", "deploy/pasang-layanan.sh"):
            self.assertTrue((self.proj / nama).exists(), nama)    # berkas proyek tidak disentuh
        arsip = list(self.home.glob("ai_asisten-cadangan-*.tar.gz"))
        self.assertEqual(len(arsip), 1)
        with tarfile.open(arsip[0]) as t:
            nama = t.getnames()
        self.assertTrue(any(n.endswith("ai_asisten/riwayat/a.json") for n in nama), nama)
        self.assertTrue(any(n.endswith(".config/ai_asisten.env") for n in nama), nama)

    def test_tanpa_cadangan(self):
        self.isi_data()
        self.ok(self.hapus("--data", "--ya", "--tanpa-cadangan"))
        self.assertEqual(list(self.home.glob("ai_asisten-cadangan-*")), [])
        self.assertFalse((self.proj / ".token").exists())

    def test_uji_kering_tidak_menghapus(self):
        self.ok(self.pasang("--web-saja"))
        self.isi_data()
        r = self.hapus("--semua", "--ya", "--uji-kering")
        self.ok(r)
        self.assertIn("+ rm -rf --", r.stdout)
        self.assertTrue((self.proj / ".token").exists())
        self.assertTrue((self.unit_dir / "ai-asisten.service").exists())
        self.assertEqual(list(self.home.glob("ai_asisten-cadangan-*")), [])

    def test_semua_hanya_yang_dipasang_install(self):
        llama_src = self.home / "llama.cpp"
        (llama_src / "build" / "bin").mkdir(parents=True)
        models = self.home / "models"
        models.mkdir()
        milik = models / "diunduh.gguf"
        milik.write_bytes(b"x")
        sendiri = models / "punyaku.gguf"
        sendiri.write_bytes(b"x")
        luar = self.tmp / "luar.gguf"            # di luar home: tidak boleh dihapus walau tercatat
        luar.write_bytes(b"x")
        agent = self.home / "agent_kerja"
        agent.mkdir()
        (agent / "hasil.py").write_text("print(1)")
        (self.home / ".config").mkdir()
        self.berkas_catatan.write_text(f"LLAMA_DIBANGUN={llama_src}\nMODEL_DIUNDUH={milik} {luar}\n")
        r = self.hapus("--semua", "--ya")
        self.ok(r)
        self.assertFalse(llama_src.exists())
        self.assertFalse(milik.exists())
        self.assertTrue(sendiri.exists())
        self.assertTrue(luar.exists())
        self.assertIn("di luar folder home/proyek", r.stderr)
        self.assertFalse(agent.exists())
        with tarfile.open(next(self.home.glob("ai_asisten-cadangan-*.tar.gz"))) as t:
            self.assertTrue(any(n.endswith("agent_kerja/hasil.py") for n in t.getnames()))

    def test_llama_cpp_milik_sendiri_dibiarkan(self):
        llama_src = self.home / "llama.cpp"
        llama_src.mkdir()
        r = self.hapus("--semua", "--ya")
        self.ok(r)
        self.assertTrue(llama_src.exists())
        self.assertIn("tidak dipasang oleh install.sh", r.stdout)

    def test_menghentikan_proses_proyek(self):
        lain = self.tmp / "lain"
        lain.mkdir()
        (lain / "asisten.py").write_text("import time\ntime.sleep(60)\n")
        milik = subprocess.Popen([sys.executable, str(self.proj / "asisten.py")])
        bukan = subprocess.Popen([sys.executable, str(lain / "asisten.py")], cwd=lain)
        self.proses += [milik, bukan]
        time.sleep(0.3)
        r = self.hapus("--ya")
        self.ok(r)
        self.assertIn("proses dihentikan", r.stdout)
        self.assertIsNotNone(milik.wait(timeout=10))
        self.assertIsNone(bukan.poll(), "proses proyek lain ikut dihentikan")


class TestLingerMilikLain(DasarPasang):
    LINGER = "yes"

    def test_linger_yang_sudah_aktif_tidak_dimatikan(self):
        self.ok(self.pasang("--web-saja"))
        self.assertNotIn("LINGER_DIAKTIFKAN", self.catatan())
        self.assertFalse(any("enable-linger" in b for b in self.panggilan()))
        self.ok(self.hapus("--ya"))
        self.assertFalse(any("disable-linger" in b for b in self.panggilan()))


class TestGantiMode(DasarPasang):
    def test_ganti_ke_web_saja_menghapus_unit_llama(self):
        self.ok(self.pasang("--tanpa-model", LLAMA_BIN=str(self.llama)))
        self.assertTrue((self.unit_dir / "llama-server.service").exists())
        self.assertIn("Wants=llama-server.service", (self.unit_dir / "ai-asisten.service").read_text())
        r = self.pasang("--web-saja")
        self.ok(r)
        self.assertFalse((self.unit_dir / "llama-server.service").exists())
        self.assertIn("layanan lama llama-server.service dihapus", r.stdout)

    def test_linger_tetap_bila_ada_layanan_lain(self):
        self.ok(self.pasang("--web-saja"))
        wants = self.unit_dir / "default.target.wants"
        wants.mkdir()
        (wants / "gameserver.service").write_text("")
        r = self.hapus("--ya")
        self.ok(r)
        self.assertIn("linger dibiarkan aktif", r.stdout)
        self.assertFalse(any("disable-linger" in b for b in self.panggilan()))


if __name__ == "__main__":
    unittest.main()
