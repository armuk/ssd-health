# SSD Health

A native macOS app that shows the health and performance of NVMe drives.

This is an independent project. It is not affiliated with or endorsed by SANDISK or Western Digital,
whose names are used only to say which drives and software it works alongside.

## Run the app

This needs Xcode and macOS 14 or later.

```sh
scripts/build-app && open "dist/SSD Health.app"
```

It shows health, live performance and history, warns about problems and slow enclosure connections, and
estimates how long a drive will last. Logs shows a timeline of events, such as new errors, heat,
disconnects and firmware changes. History can be exported as CSV files.

Closing the window removes the app from the Dock and leaves it running in the menu bar. Open it again
from there, or from Applications. ⌘Q quits it completely.

The app saves a reading every minute while it runs, with or without its window. The history is in
`~/Library/Application Support/SSD Health/history.sqlite`.

| History | Kept for |
| --- | --- |
| Every reading | 31 days |
| Hourly summaries | 13 months |
| Free space, every hour | 13 months, then one reading a day |
| Daily summaries and events | Until you delete them |

If the file passes 100 MB, readings are summarised sooner. Settings shows its size and can delete it.

The app can tell an ejected drive from one that dropped out, and warns about the second kind. It can't
notice either while it is closed. It also warns when a volume is nearly full, and marks the moments when a
drive slowed down because of heat.

Version 1.6.0 changes the history file, and 1.5.0 can't open it afterwards. A copy of the old file,
`history.backup.sqlite`, stays beside it for 30 days.

## Privacy

Drive readings stay on your Mac, and Settings can delete them. The app only reads from drives and never writes to them. The history
file holds each drive's model and serial number, an identifier for each of its volumes, and the names of volumes
that ran low on space. Exported CSV files leave out the serial number.

The app makes two kinds of request, each at most once a day unless one fails. Both can be turned off in
Settings:

- **Firmware list:** while a SANDISK or WD drive is connected, it downloads a public file from SANDISK's
  server. The file is the same for every model, but SANDISK can see your internet address, and the request
  shows that you probably have one of its drives.
- **App updates:** it asks GitHub for the latest release of this app. It never downloads or installs one.
  GitHub can see your internet address.

## drive-probe

A read-only command-line tool that checks which drive data macOS can read. It needs Xcode.

```sh
swift run drive-probe
```

NVMe health data needs a Thunderbolt or USB4 connection. An enclosure that has fallen back to
USB 3 shows up as "USB", with no health data.

## Contributing

Pull requests are built and tested on GitHub's own Macs. Licensed under the [MIT licence](LICENSE).
Report security problems as described in [SECURITY.md](SECURITY.md).
