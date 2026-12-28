# What SANDISK Dashboard shows

Read from the interface text in Dashboard 5.3.2.4 for Windows (November 2026). The app itself was
not run, so some items may only appear for certain drives.

| Dashboard item | Source on macOS | In the app |
| --- | --- | --- |
| Model, firmware, serial number | NVMe Identify | Yes |
| Drive health (normal, read-only, critical) | SMART critical warning and spare | Yes |
| Life remaining | SMART percentage used | Yes |
| Temperature and sensors 1 to 8 | SMART | Yes |
| Warning and critical temperature time | SMART | Yes |
| Data read and written, read and write commands | SMART | Yes |
| Power-on hours, power cycles, unsafe shutdowns | SMART | Yes |
| Media errors, error log entries | SMART | Yes |
| Capacity | I/O Registry | Yes |
| Volumes: file system, free space | macOS volume information | Yes |
| Interface speed: drive capability and current link | PCI registers in the I/O Registry | Yes, for the enclosure and for the drive inside it |
| Charts: read and write MB/s and IOPS | I/O Registry counters | Yes, five minutes live, plus speed in history |
| Chart: read and write queue | I/O Registry timings | Yes, with response time |
| Chart: temperature | SMART, sampled every minute | Yes, for a day, week, month or year |
| Short and extended self-test | NVMe self-test log | Shows results. macOS has no way to start one |
| TRIM now and on a schedule | macOS manages TRIM itself | Reports support only |
| Firmware update notice | The list Dashboard downloads from SANDISK | Yes, without installing |

Left out on purpose: installing firmware, secure erase, gaming mode and RGB.

Beyond Dashboard, the app keeps a history of life remaining, total data written and average speed, and a
timeline of events.

## Firmware list

Dashboard compares the drive with `lista_devices.xml`, a public file on SANDISK's download server that
holds the versions for each model. As of 27 December 2026:

- The Optimus GX 7100 is not in it. The file was last changed on 17 March 2026.
- The WD_BLACK SN7100, which the Optimus GX 7100 replaced, is in it with 7619M0WD as its newest
  version.
- Neither the file nor the entries it points to carry release notes.

## Response times

macOS adds up the time that every operation takes. Compared with timings measured directly, for reads of
4 KB and 128 KB with 1 to 32 at once, its average response time was within 11%.

## Enclosure speed

The speed comes from System Information. Drives are matched to a Thunderbolt bus by the number of the
PCI Express controller they are behind, which Apple doesn't document. When several Thunderbolt devices
share a bus, the app shows no speed rather than guess.
