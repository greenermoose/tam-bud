"""Exercise wipe decisions without submitting storage commands."""
from contextlib import ExitStack
import os
from pathlib import Path
import runpy
import struct
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

wipe = SimpleNamespace(**runpy.run_path(str(Path(__file__).parents[1] / "bin/tam-wipe")))
globals_ = wipe.main.__globals__


class WipeTests(unittest.TestCase):
    def test_nvme_succeeded_requires_action_and_global_data_erased(self):
        drive = object.__new__(wipe.Drive)
        drive.target = wipe.Target("nvme", ())
        drive.fd = -1
        for bits, action, succeeded in ((0x101, 2, True), (1, 2, False), (0x101, 4, False),
                                       (0x100, 2, False), (0x103, 2, False)):
            with patch.dict(globals_, nvme_log=lambda *_: struct.pack("<HHI", 65535, bits, action)):
                self.assertEqual(drive.status()["success"], succeeded)

    def test_device_replacement_rejected(self):
        drive = object.__new__(wipe.Drive)
        drive.target = wipe.Target("ata", (Path("/dev/sda"),))
        drive.block_fds = [100]
        drive.sequences = [1]
        with patch.dict(globals_, disk_sequence=lambda *_: 2):
            with self.assertRaisesRegex(wipe.Refusal, "identity changed"):
                drive.verify_identity()

    def test_active_namespace_missing_from_kernel_inventory_is_refused(self):
        drive = object.__new__(wipe.Drive)
        drive.target = wipe.Target("nvme", (Path("nvme0n1"),))
        drive.fd = -1
        active = struct.pack("<1024I", 1, 2, *([0] * 1022))
        with patch.dict(globals_, attr=lambda *_: "1",
                        nvme_cmd=Mock(side_effect=[bytes(4096), active])):
            with self.assertRaisesRegex(wipe.Refusal, "namespace scope"):
                drive.identify()

    def test_ata_descriptor_and_sanitize_status(self):
        drive = object.__new__(wipe.Drive)
        drive.target = wipe.Target("ata", ())
        drive.fd = -1
        descriptor = bytes((9, 12, 1, 0, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0x50))
        sense = bytes((0x72, 1, 0, 0x1d, 0, 0, 0, 14)) + descriptor
        self.assertEqual(wipe.ata_descriptor(sense), descriptor)
        with self.assertRaises(wipe.Refusal):
            wipe.ata_descriptor(sense[:-1])
        with patch.dict(globals_, ata_cmd=lambda *_args, **_kwargs: descriptor):
            self.assertTrue(drive.status()["success"])

    def test_libata_descriptor_mode_is_restored(self):
        page = bytes((10, 10, 2, 0, 0, 0, 0, 0, 255, 255, 0, 0))
        enabled = page[:2] + bytes((6,)) + page[3:]
        select = Mock()
        with patch.dict(globals_, control_page=Mock(side_effect=[page, enabled]),
                        set_control_page=select):
            with ExitStack() as stack:
                wipe.enable_descriptor_sense(stack, -1)
                select.assert_called_once_with(-1, enabled)
        select.assert_called_with(-1, page)
        self.assertEqual(select.call_count, 2)

    def test_ata_start_passes_reviewed_pattern_and_count(self):
        drive = object.__new__(wipe.Drive)
        drive.fd = -1
        command = Mock()
        with patch.dict(globals_, ata_cmd=command):
            drive.start(dict(method="ata-overwrite", passes=3, pattern=0x12345678))
        command.assert_called_once_with(-1, 0xb4, feature=0x14, extend=True,
                                        sector_count=3, lba=0x4f5712345678)

    def test_missing_profile_blocks_drive_even_if_capable(self):
        drive = SimpleNamespace(target=wipe.Target("nvme", ()),
                                identity=dict(model="fixture", serial="123", capacity=512,
                                              firmware="1", media="ssd"),
                                supported={"nvme-block"})
        with self.assertRaisesRegex(wipe.Refusal, "lack a reviewed profile"):
            wipe.profile_for(drive, {})

    def test_native_ata_port_sysfs_layout(self):
        with tempfile.TemporaryDirectory() as root:
            sys_path = Path(root)
            pci = sys_path / "bus/pci"
            pci.mkdir(parents=True)
            device = sys_path / "devices/pci0000:00/0000:00:01.0"
            port = device / "ata1"
            port_class = port / "ata_port/ata1"
            disk = port / "host0/target0:0:0/0:0:0:0/block/sda"
            port_class.mkdir(parents=True)
            disk.mkdir(parents=True)
            (disk / "removable").write_text("0")
            (device / "subsystem").symlink_to(pci)
            ata = sys_path / "class/ata_port"
            block = sys_path / "class/block"
            ata.mkdir(parents=True)
            block.mkdir()
            (ata / "ata1").symlink_to(port_class)
            (block / "sda").symlink_to(disk)
            with patch.dict(globals_, SYS=sys_path):
                self.assertEqual(wipe.inventory(), [wipe.Target("ata", (disk,))])

    def test_duplicate_serial_blocks_both_drives(self):
        targets = [wipe.Target("ata", (Path("sda"),)), wipe.Target("ata", (Path("sdb"),))]
        with patch.dict(globals_, inventory=lambda: targets, check_idle=Mock(),
                        Drive=lambda *_: SimpleNamespace(identity={"serial": "same"}),
                        profile_for=lambda *_: {}):
            self.assertEqual([row[3] for row in wipe.scan([], [], {})],
                             ["Duplicate serial", "Duplicate serial"])

    def test_protected_media_and_mounts_block_target(self):
        with tempfile.TemporaryDirectory() as root:
            disk = Path(root)
            target = wipe.Target("ata", (disk,))
            with self.assertRaisesRegex(wipe.Refusal, "protected"):
                wipe.check_idle(target, [], [disk])
            (disk / "holders").mkdir()
            (disk / "dev").write_text("8:0")
            mount = wipe.Mount(1, "8:0", "/", "/mnt/unsafe", "ro", "ext4", "ro")
            with self.assertRaisesRegex(wipe.Refusal, "mounted"):
                wipe.check_idle(target, [mount], [])

    def test_report_path_must_resolve_to_separate_usb_mount(self):
        mount = wipe.Mount(10, "8:1", "/", "/mnt/report", "rw", "ext4", "rw")
        with tempfile.TemporaryDirectory() as path, ExitStack() as stack:
            usb = Path("/sys/report-disk")
            with patch.dict(globals_, mount_id=lambda *_: 10, block=lambda *_: usb,
                            dev_id=lambda *_: "8:1", bus=lambda *_: True):
                fd, disk = wipe.output_dir(stack, path, [mount], Path("/sys/boot-disk"))
                self.assertEqual(disk, usb)
                self.assertTrue(os.fstat(fd).st_mode)
                with self.assertRaisesRegex(wipe.Refusal, "separate"):
                    wipe.output_dir(stack, path, [mount], usb)
                with self.assertRaisesRegex(wipe.Refusal, "writable"):
                    wipe.output_dir(stack, path, [], usb)

    def test_swap_file_blocks_target(self):
        with tempfile.TemporaryDirectory() as root:
            disk = Path(root)
            swapfile = disk / "swap"
            swapfile.touch()
            (disk / "holders").mkdir()
            (disk / "dev").write_text(wipe.dev_id(swapfile.stat().st_dev))
            path = lambda name: (SimpleNamespace(read_text=lambda:
                                 f"Filename Type Size Used Priority\n{swapfile} file 1 0 -2\n")
                                 if name == "/proc/swaps" else Path(name))
            with patch.dict(globals_, Path=path):
                with self.assertRaisesRegex(wipe.Refusal, "active swap"):
                    wipe.check_idle(wipe.Target("ata", (disk,)), [], [])

    def test_stale_success_requires_new_evidence(self):
        status = dict(running=False, success=True)
        drive = SimpleNamespace(target=wipe.Target("nvme", ()), status=lambda: status)
        with self.assertRaisesRegex(wipe.Refusal, "baseline"):
            wipe.complete(drive, {"deadline_seconds": 1}, status, -1)

    def test_new_progress_distinguishes_success_and_is_persisted(self):
        status = dict(running=False, success=True)
        progress = dict(running=True, progress=33000, action=2)
        drive = SimpleNamespace(target=wipe.Target("nvme", ()),
                                status=Mock(side_effect=[progress, status]))
        with tempfile.TemporaryDirectory() as path, ExitStack() as stack:
            directory = wipe.hold(stack, path, os.O_RDONLY | os.O_DIRECTORY)
            with patch.object(wipe.time, "sleep"):
                self.assertEqual(wipe.complete(drive, {"deadline_seconds": 1}, status, directory),
                                 status)
            self.assertEqual(wipe.read_event(directory, "in-progress")["status"], progress)

    def test_report_publish_is_atomic_and_does_not_overwrite(self):
        with tempfile.TemporaryDirectory() as path, ExitStack() as stack:
            directory = wipe.hold(stack, path, os.O_RDONLY | os.O_DIRECTORY)
            with patch.dict(globals_, write_new=Mock(side_effect=OSError("USB failure"))):
                with self.assertRaises(OSError):
                    wipe.publish(directory, {}, "certificate")
                self.assertFalse(Path(path, "result").exists())
            wipe.publish(directory, {"test": True}, "certificate")
            with self.assertRaises(OSError):
                wipe.publish(directory, {}, "other")
            self.assertEqual(Path(path, "result/certificate.txt").read_text(), "certificate")

    def test_export_failure_before_intent_never_submits(self):
        target = wipe.Target("ata", (Path("sda"),))
        identity = dict(model="Fixture", serial="123")
        profile = dict(method="ata-block")
        drive = Mock(identity=identity)
        drive.health.return_value = {"warning": 0}
        drive.status.return_value = {"idle": True}
        with tempfile.TemporaryDirectory() as path, ExitStack() as stack:
            export = wipe.hold(stack, path, os.O_RDONLY | os.O_DIRECTORY)
            with patch.dict(globals_, Drive=Mock(return_value=drive),
                            prompt=Mock(return_value="PURGE 123"), profile_for=Mock(return_value=profile),
                            journal=Mock(side_effect=OSError("USB failure"))):
                with self.assertRaisesRegex(OSError, "USB failure"):
                    wipe.purge(export, Path("report"), Path("boot"),
                               (target, identity, profile, ""), {}, "fixture", {})
        drive.start.assert_not_called()

    def test_verified_result_requires_validation_before_certificate(self):
        fields = dict(schema=1, profile_sha256="fixture", id="abc", started="01",
                      asset="laptop", source="reuse", classification="unknown",
                      location="station", operator="operator", organization="org",
                      contact="operator@example.test", tools={"tam": "test"},
                      drive=dict(model="model", serial="serial", capacity=512,
                                 media="ssd", firmware="1"),
                      profile=dict(id="profile", approved_by="reviewer", method="nvme-block",
                                   vendor="manufacturer", ieee_clause="fixture",
                                   vendor_evidence="fixture"))
        with tempfile.TemporaryDirectory() as path, ExitStack() as stack:
            directory = wipe.hold(stack, path, os.O_RDONLY | os.O_DIRECTORY)
            wipe.journal(directory, "attempt", fields)
            wipe.journal(directory, "submission-intent", {"time": "02"})
            wipe.journal(directory, "submitted", {"time": "03"})
            wipe.journal(directory, "verified", {"id": "abc", "time": "04",
                                                 "status": {"success": True}})
            with patch.dict(globals_, prompt=Mock(return_value="")):
                self.assertEqual(wipe.validate(directory, "fixture"), "verified, validation pending")
            self.assertFalse(Path(path, "result").exists())
            inputs = ["ACCEPT", "reviewer", "checked", "reuse", "reviewer@example.test"]
            with patch.dict(globals_, prompt=Mock(side_effect=inputs)):
                self.assertEqual(wipe.validate(directory, "fixture"), "accepted")
            certificate = Path(path, "result/certificate.txt").read_text()
            self.assertIn("Method: Purge", certificate)
            self.assertIn("Serial: serial", certificate)

    def test_interrupted_attempt_cannot_generate_certificate(self):
        with tempfile.TemporaryDirectory() as path, ExitStack() as stack:
            directory = wipe.hold(stack, path, os.O_RDONLY | os.O_DIRECTORY)
            wipe.journal(directory, "attempt", {"schema": 1, "profile_sha256": "fixture"})
            with patch.dict(globals_, prompt=Mock(side_effect=["REVIEWED", "Reviewer", "findings"])):
                self.assertEqual(wipe.validate(directory, "fixture"), "reviewed-indeterminate")
            self.assertFalse(Path(path, "result").exists())
            self.assertTrue(Path(path, "reviewed.json").exists())


if __name__ == "__main__":
    unittest.main()
