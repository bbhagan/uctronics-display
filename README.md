# uctronics-display

Quick one-line install:

```
curl -fsSL https://raw.githubusercontent.com/bbhagan/uctronics-display/main/install.sh | sudo bash
```

Installs the display service for the UCTRONICS Pi 5 Rack Pro's 0.96" color LCD. It also works for the Pi 4 rack with the same LCD. The screen shows the Pi's IP address, CPU, RAM, disk and temperature.

It builds UCTRONICS' [SKU_RM0004](https://github.com/UCTRONICS/SKU_RM0004) software. It turns on I2C and the rack's safe-shutdown button in `config.txt`, and runs the display as `uctronics-display.service`. On the first install, reboot when it asks, and the display starts by itself.

## Options

Set these after `sudo`, for example:

```
curl -fsSL https://raw.githubusercontent.com/bbhagan/uctronics-display/main/install.sh | sudo UCD_TEMP=C UCD_IP=wlan0 bash
```

| Variable | Meaning | Default |
|---|---|---|
| `UCD_TEMP` | Temperature unit, `C` or `F` | `F` |
| `UCD_IP` | Which interface's IP address to show, `eth0` or `wlan0` | `eth0` |
| `UCD_REF` | SKU_RM0004 commit or branch to build | the tested commit |

## Changes from the upstream software

- **Disk readout:** upstream only reads `/dev/sda`, so a Pi that boots from NVMe or an SD card shows 0 GB. This installer shows the root filesystem instead.
- **Restarts on failure:** the display program exits if I2C isn't ready yet, so the service restarts it.
- **Old software:** it finds and removes any install of `U6143_ssd1306`, which an earlier version of this repo installed. That program drives a different, monochrome display and leaves this LCD blank. The installer looks for:
  - a running `display` process
  - `/usr/local/bin/U6143_ssd1306`
  - systemd units that run it
  - UCTRONICS' startup block in `/etc/rc.local`, and the `./display &` lines from its README (`rc.local` is backed up to `/etc/rc.local.bak-uctronics` first)
  - `@reboot` cron lines
  - git clones of `U6143_ssd1306` or the old `uctronics-display` in `/root` or `/home/*`

  It deletes a folder only if it's a git clone of one of those two repos. It also stops any copy of SKU_RM0004's `display` that you started by hand, because two programs drawing on the same screen garble it.

## Managing it

```
systemctl status uctronics-display
journalctl -u uctronics-display -f
sudo i2cdetect -y 1      # the display should show up on I2C bus 1
```

To uninstall, run `sudo systemctl disable --now uctronics-display`, then `sudo rm /etc/systemd/system/uctronics-display.service` and `sudo rm -rf /opt/uctronics-display`.
