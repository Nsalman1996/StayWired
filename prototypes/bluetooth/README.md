# Bluetooth link prototype

Checks whether StayWired can work without the phone cable. It sends plain data over a private, paired and encrypted Bluetooth channel (RFCOMM), because macOS does not let apps receive phone calls or music over the standard Bluetooth audio profiles.

Run `./run.sh <empty work folder>` with a phone paired over Bluetooth and connected over USB. The folder is wiped first.

The phone side runs through `adb`, so it has to be started again after the phone restarts.
