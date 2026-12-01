# Sanitizing a laptop with tam wipe

`tam wipe` inventories attached storage and runs firmware sanitization from an
offline Linux console. The operator verifies the physical inventory against
the detected drives. Storage disabled in firmware or hidden behind a
controller may be absent from Linux.

## Live image

Use an x86-64 Archiso squashfs profile with the standard overlay and mkinitcpio
Archiso hook. Stage the Tamlinux command with `PREFIX=/usr`, its runtime
libraries, `/usr/bin/tam-wipe`, the Arch `python` package, and
`/usr/share/tamlinux/wipe/profiles.json`. Use a root VT, no automatic mounts,
no swap, and no services that open or activate target disks. Boot a USB written
as the raw ISO image with explicit `copytoram=n`. The live root uses a
RAM-backed overlay over the read-only squashfs and leaves the boot USB
mounted. The boot path and overlay backing are verified before submission.

Mount a separate ext4 or FAT USB volume for reports before opening the
interactive command. Use that same report directory for all attempts on
the laptop. Export files hold serials and operator details, so keep the
volume under the same custody as the paper certificates.

## Drive approval

The installed manifest starts with `{"schema": 1, "profiles": []}`. Add
approved entries in the ISO build source before making the image. The
workflow reads the installed copy from the read-only squashfs.

Each entry contains these string fields:

- `id`, `approved_by`, `vendor`, `model`, `firmware`
- `media` (`ssd` or `hdd`)
- `method` (`nvme-block` for NVMe SSD, `ata-block` for SATA SSD,
  or `ata-overwrite` for SATA HDD)
- `ieee_clause`, `vendor_evidence` (revision and locator), and `coverage`
  (evidence for the approved scope, including inaccessible areas)

Also give the full capacity in bytes as `capacity` and the qualified
completion budget as integer `deadline_seconds` (up to seven days).
ATA overwrite entries include integer `passes` (1–7) and a 32-bit unsigned
`pattern`. Match model and firmware to the drive's IDENTIFY strings.
Approve only exact combinations tested against the applicable IEEE 2883
clause and vendor documentation. Require the coverage evidence to address
spare, remapped, inaccessible and protected areas relevant to the model.

Before production use, cross-check the submitted method, completion, and
drive condition against `nvme-cli` or `hdparm` on an authorized sacrificial
drive with sample data. Verify reuse and report retention after reboot.
Qualify the live kernel too. For a confirmed SATA target, the helper uses
the libata Control mode page to request ATA descriptor sense if needed and
restores the previous live-kernel setting afterwards. A kernel/controller
that cannot provide complete 48-bit status registers will fail preflight.

## Run and retain the evidence

1. From the VT, use `tam wipe --list` to inspect attached media. Start
   `tam wipe`, select the report directory and identify the laptop.
2. Compare the drive identity and full scope against the physical device.
   Select one drive and type the displayed confirmation to start Purge.
3. Review the verified result, health and anomalies. Accept or reject it
   with a rationale and record the media disposition. For a deferred
   decision, use `tam wipe --review RUN_DIR` from the same image.
4. Retain each `wipe-…` attempt directory. The accepted result contains
   `result/record.json` and `result/certificate.txt` for signatures. The
   JSON files beside `result` retain submission and verification evidence.
   Keep the original records under operator custody. They are unsigned.
5. A timeout, interruption, failed export, or uncertain result leaves an
   incomplete attempt. The device may still be sanitizing. Inspect its
   status separately and review the outstanding attempt before any retry.
   Reconcile all in-scope media and sign the accepted records before reuse.

[NIST SP 800-88 Rev. 2](https://doi.org/10.6028/NIST.SP.800-88r2) describes
verification, validation and the certificate in §§4.5–4.6 and Appendix C.
[IEEE 2883-2022](https://standards.ieee.org/ieee/2883/10277/) specifies
technology-specific sanitization methods.
