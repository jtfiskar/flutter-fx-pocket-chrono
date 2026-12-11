# FX Pocket Pro — BLE protocol

> Derived from the device firmware's interface contract. Not an official
> specification. Reproduced here so that anyone can talk to the device from
> their own software. Field layouts are what the firmware does today and may
> change in future firmware.

Unlike the Pocket V2 and D1, which broadcast shots in their advertisement,
the Pocket Pro is a **connected GATT device**: you connect, subscribe to a
characteristic, and get one notification per shot.

Firmware **1.10.149 and later** (the "environmentals" firmware) also says
what temperature, humidity and pressure it is using for its BC, and where
each came from, and takes the weather from the phone. That is sections 4
and 5.

Chrono Lite implements everything in this document. The protocol is pure
Dart in `lib/services/pocket_pro_weather.dart` and the velocity parser in
`lib/services/pocket_pro_client.dart`; the connection logic is
`lib/services/pocket_pro_link.dart`. The tests in
`test/pocket_pro_weather_test.dart` and `test/pocket_pro_parser_test.dart`
hold byte-level vectors, and `test/pocket_pro_link_test.dart` covers the
connection behaviour described below against a fake device.

---

## 1. Finding the device

| Property | Value |
|---|---|
| Advertised name | starts with `FX Pocket Pro` (then `-` and four hex digits) |
| Velocity Radar Service (VRS) | `5445883a-3cab-42e5-b625-ca4e243f5a2c` |

The name is in the advertisement and the service UUID in the scan response.
On iOS the service UUID may not be filled in until the phone has connected
once, so accept either. Match the name with `startsWith`, never `==`.

The unit asks for an encrypted link as soon as you connect, and bonds with
the phone (no passkey). Depending on the platform, the phone may ask the
shooter to confirm the pairing the first time.

## 2. Characteristics

On the Velocity Radar Service, `5445883a-3cab-42e5-b625-ca4e243f5a…`:

| UUID (last 2 bytes) | Name | Properties | Purpose |
|---|---|---|---|
| `…5A2D` | Velocity | notify | One ASCII packet per shot. **This is the one you want.** |
| `…5A2E` | Command | write (with response) | ASCII commands: the weather (§5.1) and `REDISCOVER` (§5.3) |
| `…5A31` | Settings | read, write | Firmware 1.10.122 and later. Read here only to recognise environmentals firmware (§5.2) |

On the **Environment service**, `5445883a-3cab-42e5-b625-ca4e243f5a37`
(environmentals firmware only):

| UUID (last 2 bytes) | Name | Properties | Purpose |
|---|---|---|---|
| `…5A36` | Weather in use | read, notify, 8 bytes | What the unit uses for the air now (§4) |

The Environment service is **its own service, not part of VRS**. It is
registered after the firmware-update service so that every handle older
firmware had stays where it was. Other characteristics in VRS are not used
by Chrono Lite.

## 3. Velocity notification (`…5A2D`)

ASCII, comma-separated, NUL-terminated:

```
fps,angle,bc,bc_type
3200.5,1.5,0.013,1
```

| Field | Meaning |
|---|---|
| `fps` | Muzzle velocity, feet per second |
| `angle` | Degrees |
| `bc` | The unit's BC estimate. `0.000` means no estimate (drag model None, or the fit failed), not a BC of zero |
| `bc_type` | Drag model: `0` None, `1` G1, `2` G7, `3` RA4, `4` GA |

**One notification is one shot.** Do not debounce: two shots fired close
together are two notifications. Tolerate trailing NULs and whitespace, and
reject anything that is not a finite, positive, plausible velocity.

## 4. The air in use (`…5A36`, environmentals firmware)

The unit's temperature, humidity and pressure sensor sits inside its case,
and the case warms while the unit runs. So the unit's own temperature is an
**estimate** (its screen shows it as `~24°C`); humidity is corrected for the
warm case, and pressure is unaffected. All three go into the BC the unit
works out. This record says which values it is using and where each came
from.

### 4.1 The record

8 bytes, little-endian:

| Bytes | Field | Encoding |
|---|---|---|
| 0 | version | `1` |
| 1 | weather flags | see 4.2 |
| 2–3 | temperature | int16, 0.1 °C |
| 4–5 | relative humidity | uint16, 0.1 % |
| 6–7 | pressure | uint16, 0.1 hPa, **station** (absolute) pressure |

A read that returns **0 bytes** means the unit has no record yet (it is
still on its boot screen). That is "unknown", not zeros. Accept a record
longer than 8 bytes: later firmware may append fields.

### 4.2 Weather flags

| Bits | Meaning |
|---|---|
| 0 | The temperature is air temperature (from the phone, or typed in) |
| 1–2 | Temperature source |
| 3–4 | Humidity source |
| 5–6 | Pressure source |
| 7 | Bits 1–6 are valid |

Each source is:

| Code | Source | Notes |
|---|---|---|
| 0 | the unit's sensor | For temperature, **the estimate** |
| 1 | weather station | What the phone sent since the unit was switched on |
| 2 | manual | Typed into the unit |
| 3 | unavailable | From the sensor, but nothing read yet since power-on: the value is zero and means nothing |

The same byte is in the headers of sessions the unit saves. Sessions saved
before environmentals firmware only ever set bit 0, and their bit 7 is
clear: read bits 1–6 only when bit 7 is set.

### 4.3 Subscribe, don't poll

- The unit sends the current record when you subscribe, usually within
  100 ms. After that it notifies whenever the record changes: it checks
  once a second (the estimate drifts as the case warms) and within about
  50 ms of a weather value arriving.
- **Firmware 1.10.149** sends the record on subscribe only when the
  subscription goes from off to on. A bonded phone's subscription is
  restored by the unit when it reconnects, so the record goes out before
  your app listens, and your own subscribe changes nothing. If no record
  arrives within a few seconds of subscribing, read the characteristic
  once. 1.10.154 and later send it on every subscribe.
- **Don't read straight after subscribing.** flutter_blue_plus on Android
  ends a read at the first value it sees for that characteristic, a
  notification included, and lets the next operation start while the
  platform's read is still out. That next operation is then refused as busy.
- If the subscribe itself is refused, read the record instead: now, every
  few seconds (Chrono Lite reads every 10 s), and after each send.

## 5. Sending the weather (environmentals firmware)

### 5.1 The commands

Write each value to the Command characteristic (`…5A2E`) as plain ASCII,
**one value per write**, so each fits a 20-byte write at the default MTU:

| Command | Value | Range |
|---|---|---|
| `WT:<°C>` | air temperature | −60 … 70 |
| `WH:<%>` | relative humidity | 0 … 100 |
| `WP:<hPa>` | **station** (absolute) pressure | 500 … 1100 |

```
WT:21.4
WH:56.0
WP:1003.25
```

- **No terminator.** The unit refuses a write whose text is shorter than the
  write, so do not send a trailing NUL.
- At most three decimals.
- **Station pressure, not sea-level.** A weather report's pressure is
  reduced to sea level; at 300 m that is about 35 hPa more than the air
  where you stand. Send what a barometer reads at the shooting position.
- A value out of range or malformed is ignored, and the previous value
  stays.
- **The write is acknowledged whether or not the unit took the value.**
  Watch the weather-in-use record (§4) to see what it uses.
- The unit keeps each value until it is switched off, whatever its sources
  are set to. It **uses** a value only where that quantity's source is
  Weather Station. On the unit, sources are set in
  **Settings › Sensors › Environment**. Out of the box, temperature is on
  Weather Station, and pressure and humidity are on the On-board Sensor
  (which, unlike the temperature, need no correction from the phone).

### 5.2 Knowing environmentals firmware

Decide from what the unit exposes, never from its version string:

1. **The Environment service is there** after discovery: environmentals
   firmware.
2. **It isn't, but the Settings characteristic (`…5A31`) is:** read it. A
   snapshot that lists tags `0x15` (pressure source) and `0x16` (humidity
   source) is environmentals firmware **seen through a stale table** (§5.3).
   One without them is older firmware: don't send `W…` commands or
   `REDISCOVER` to it.

Only as much of the snapshot as that check needs:

```
byte 0   protocol version = 1
byte 1   flags (reserved)
byte 2   device state
byte 3   count of TLVs that follow
byte 4…  [tag u8][len u8][value: len bytes], ascending tag
```

Skip tags you don't know by their length, and treat a known tag whose
length is not what you expect as unknown. Both source tags are one byte.

### 5.3 Stale tables and `REDISCOVER`

Phones keep a bonded device's attribute table between connections. A phone
that cached the Pocket Pro's table under older firmware keeps using it
after an update. Every old handle still works, because none moved, but the
phone does not see the Environment service.

The fix is `REDISCOVER`, written to the Command characteristic as plain
ASCII. The unit then sends Service Changed for its whole table to that
phone:

- Send it **at most once per connection**, and **only** when §5.2 says
  "environmentals firmware seen through a stale table".
- **iOS** hears Service Changed and reports it (flutter_blue_plus:
  `BluetoothDevice.onServicesReset`). Discover again and subscribe again;
  every handle may have moved.
- **Android** seldom passes it on. Clear the platform's cache yourself
  (flutter_blue_plus: `clearGattCache`, then wait a moment), then discover
  and subscribe again.
- Shots keep arriving on the stale table until then, so send it after the
  link is up rather than holding the link back for it.
- Still no Environment service after that: the phone keeps its old table.
  Sending the weather still works, because the Command characteristic never
  moved. To see the weather in use, forget the unit in the phone's Bluetooth
  settings and connect again.

The unit also sends Service Changed by itself after a firmware update. Treat
any Service Changed like a link that dropped and came back: let go of every
subscription, discover, subscribe again. Cap how many you act on per
connection, so a misbehaving peer can't keep the radio busy. Past the cap,
drop the connection rather than stay on a table the phone has thrown away:
Chrono Lite acts on three, then disconnects and reconnects clean, after
a pause that doubles each time it happens again (10 s up to five minutes),
so a unit that does this on every connection can't keep the radio
connecting either.

## 6. Trying it

### With the app

1. Connect to a Pocket Pro on firmware 1.10.149 or later.
2. The **AIR IN USE** card appears under the energy strip. Right after the
   unit is switched on, the temperature shows as `~NN.N` with ESTIMATE
   under it, the same figure the unit shows with its `~`.
3. Tap **SEND WEATHER**, type an air temperature, and send it. The card's
   temperature switches to FROM PHONE, and the unit's screen shows it with
   a decimal and no `~`.
4. Send humidity or pressure while those are still on the On-board Sensor:
   the card says the unit isn't using them, and where to change that.
5. Tap the values to switch between °C · hPa and °F · inHg.

### With a generic BLE tool

nRF Connect, LightBlue or similar:

1. Scan, connect to `FX Pocket Pro-…`, and accept pairing if asked.
2. In service `…5A37`, enable notifications on `…5A36`. Decode the 8 bytes
   using §4.
3. In service `…5A2C`, write `WT:21.4` as text (no terminator) to `…5A2E`.
   Within about 50 ms the record on `…5A36` changes: the temperature is
   21.4 and its source is 1.
4. If `…5A37` isn't listed but the unit is on 1.10.149 or later, write
   `REDISCOVER` to `…5A2E`, or forget the unit in the phone's Bluetooth
   settings, and connect again.
