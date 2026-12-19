(** The devices a [bluetooth] or [thunderbolt_usb] watch sees, read from
    the commands [bridge.py] ran ([parse_macos_bluetooth_json],
    [parse_linux_bluetoothctl], [parse_macos_thunderbolt_usb_json],
    [parse_linux_lsusb] and [diff_device_sets] of [detectors.py]).
    Each reader takes a command's output as it came, and reads it as
    UTF-8 with each invalid run replaced by U+FFFD
    ({!Signal_text.decode_replace}), as the bridge decoded it. Running the
    commands and polling stay with the caller. *)

type bus = Thunderbolt | Usb

type t = private
  | Bluetooth_profiled of {
      address : string;
      name : string;
      minor_type : Yojson.Safe.t;  (** [device_minorType], [`Null] when absent. *)
      rssi : Yojson.Safe.t;  (** [device_rssi], [`Null] when absent. *)
      battery : Yojson.Safe.t;  (** [device_batteryLevelMain], [`Null] when absent. *)
    }  (** A connected device of [system_profiler SPBluetoothDataType -json]. *)
  | Bluetooth_listed of { address : string; name : string }
      (** A line of [bluetoothctl devices Connected]. *)
  | Bus_profiled of { bus : bus; name : string; vendor : string option; product : string option; serial : string option }
      (** A node of [system_profiler SPThunderboltDataType SPUSBDataType
          -json]. The name is not empty, and a USB node has a vendor,
          product or serial. *)
  | Usb_listed of { bus_number : string; device_number : string; vid_pid : string; name : string }
      (** A line of [lsusb]: the bus and device numbers as written, the
          [ID] text, and the name or, when the line has none, the [ID]
          text. *)

type devices
(** The devices one probe found, by id, the key Python kept a device
    under: the address for Bluetooth; [transport|vendor|product|serial]
    for a profiled node, the parts it lacks left out and the name standing
    for a missing serial; [usb|vid_pid|bus:device] for an [lsusb] line. A
    later device with an id already seen replaces it where the first one
    stood, as a Python dict keeps the order of first insertion. *)

val empty : devices

val of_macos_bluetooth : string -> (devices, string) result
(** The connected devices of every section of [SPBluetoothDataType]: for
    each device object, its address stripped, or its name when the
    address is missing or empty. A part of the wrong JSON type is
    skipped, as Python skipped it. The error is
    {!Signal_json.of_string}'s, where Python's [json.loads] raised.

    Differs from Python on purpose:
    - The JSON is read as {!Signal_json.of_string} reads it: nesting past
      64, [NaN], [Infinity] and a number past a float are refused. Python
      read them; a [NaN] or an infinity then made the signal unwritable.
    - An address that is a list or an object is taken as missing. Python
      used its Python [repr] as the address. A number or a boolean is
      written as Python's [str()] wrote it. *)

val of_bluetoothctl : string -> devices
(** Lines [Device], an address of 17 hex digits and colons, then a name,
    whitespace around each. *)

val of_macos_hardware : string -> (devices, string) result
(** The nodes of [SPThunderboltDataType], then of [SPUSBDataType], each
    with the nodes under its [_items] and [items], depth first. A node is
    a device when it has a name ([_name], else [device_name]) and, on USB,
    a vendor ([vendor_id], else [vendor_name]), product ([product_id], else
    [device_id]) or serial ([serial_num], else [domain_uuid]). Each is
    stripped; an empty one is absent. A key whose value is empty, zero,
    [false] or [null] falls through to the next one, as Python's [or] did.

    Differs from Python as {!of_macos_bluetooth} does: the JSON is read by
    {!Signal_json.of_string}, and a list or object where text belongs is
    taken as missing. *)

val of_lsusb : string -> devices
(** Lines [Bus N Device N: ID vid:pid name], read as Python's regular
    expression did: [N] in decimal digits of any script, whitespace being
    [str.isspace]'s. *)

type change = private Connected of t | Disconnected of t

val diff : name_filter:string option -> previous:devices -> devices -> change list
(** The devices of the second set missing from [previous], in its order,
    then those of [previous] missing from the second set. With a filter
    whose lowercased ({!Signal_text.lower}) text stripped is not empty,
    only devices whose lowercased name or id holds it. *)

val signal : change -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The signal for a change, without [trigger_kind] and [observed_at]:
    [bluetooth] for a Bluetooth device and [thunderbolt_usb] for the
    others, with [event] ([connected] or [disconnected]) and [device], the
    object Python built: its id, [name], then [address], [minor_type],
    [rssi] and [battery] for a profiled Bluetooth device, [address] for a
    listed one, [vendor], [product] and [serial] for a profiled node,
    [vendor] and [product] for an [lsusb] line, and last [transport]. *)
