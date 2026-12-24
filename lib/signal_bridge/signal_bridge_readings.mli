(** What the programs of macOS and Linux tell about this computer. *)

val holding : string -> string -> bool
(** [holding part text]: whether the text holds this part, whatever the case. *)

type device = { id : string; name : string; about : (string * Yojson.Safe.t) list }

val bluetooth_of_system_profiler : string -> device list
(** The connected ones in [system_profiler SPBluetoothDataType -json]. Raises
    [Failure] for text that is not such a listing, as the next one does. *)

val bluetooth_of_bluetoothctl : string -> device list
(** [bluetoothctl devices Connected]. *)

val ports_of_system_profiler : string -> device list
(** Thunderbolt and USB devices in [system_profiler SPThunderboltDataType
    SPUSBDataType SPUSBHostDataType -json]. Up to macOS 15 the USB ones are in
    the second listing, later in the third. *)

val ports_of_lsusb : string -> device list

val wifi_of_ipconfig : string -> string option
(** The network's name in [ipconfig getsummary]. macOS writes [<redacted>] for
    a program that may not know where the computer is. *)

val wifi_interface : string -> string option
(** In [networksetup -listallhardwareports]. *)

val wifi_of_nmcli : string -> string option
(** [nmcli -t -f active,ssid dev wifi]. *)

val ps : string list
(** The command whose text {!processes} reads. *)

val processes : own:int -> name:string -> string -> (int * string) list
(** The process ids and program names in what {!ps} writes whose name or
    arguments hold this text, whatever the case. Without process [own], other
    bridges and [ps] itself, which all name the text or are gone at once. *)

type power = {
  mains : bool option;  (** Whether the computer runs on the mains, when it tells. *)
  percent : int option;
  charging : string option;  (** [charging], [discharging], [charged] or [not_charging]. *)
}

val power_of_pmset : string -> power
(** [pmset -g batt]. *)

val power_of_sysfs : (string -> string option) list -> power
(** For each entry of [/sys/class/power_supply], what its files hold. *)
