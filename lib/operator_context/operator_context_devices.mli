(** The operator's registered devices and each one's last value per signal,
    in [operator_context.json] (0600), at
    {!Config_dir_resolver.operator_context_json_path_for_base_path}.

    Each change reads the whole file in this server's turn on the path and
    replaces it with the whole list ({!Operator_context_private_file}). The file holds one value per device and signal, and no
    coordinates: a position is stored only as its fits. Open tabs, the
    connection, viewing and report numbers are in memory
    ({!Operator_context_tabs}), never here.

    A file that does not read is never written over. Values are removed
    only when the operator turns a signal off or forgets a device, never
    because time passed. *)

open Operator_context_ids
module Signal = Operator_context_signal

(** The account a device belongs to, as the auth layer names it. *)
module Account_id : sig
  type t

  val of_string : string -> t option
  (** [None] when empty. *)

  val to_string : t -> string
  val equal : t -> t -> bool
end

(** The name the operator gave the device. *)
module Device_label : sig
  type t

  val of_string : string -> t option
  (** Trimmed. [None] when nothing is left, when it is longer than 128
      bytes, not UTF-8, or holds a control character. *)

  val to_string : t -> string
end

type device =
  { id : Device_id.t
  ; account : Account_id.t
  ; label : Device_label.t
  ; place : Operator_context_place_fit.judgement Signal.signal_state
  ; time_zone : Signal.time_zone Signal.signal_state
  ; presence : Signal.presence Signal.signal_state
  ; viewing_on : bool  (** The value is worked out in memory from the open tabs. *)
  ; battery : Signal.battery Signal.signal_state
  ; network : Signal.network Signal.signal_state
  }

type error =
  | Malformed of { path : string; detail : string }
      (** The file does not read. [detail] names the key, never the file's text. *)
  | Store_failed of { path : string; detail : string }

val error_to_string : error -> string

val list : path:string -> (device list, error) result
(** In the order they were registered. No file is no devices. *)

type registered =
  | Registered of device  (** Every signal off. *)
  | Label_taken  (** The account already has a device of that name. *)

val register : path:string -> account:Account_id.t -> Device_label.t -> (registered, error) result

type forgotten =
  | Forgotten
  | Not_there

val forget : path:string -> Device_id.t -> (forgotten, error) result
(** Removes the device and all its values, whatever account it belongs to:
    an Admin forgets the device of an account that is no longer Admin. This
    function does not check who asks: its caller checks that the caller is
    an Admin. *)

type switched =
  | Switched of device
  | Device_forgotten  (** Not there, or another account's. *)

val start_signal :
  path:string -> account:Account_id.t -> Device_id.t -> Signal.signal -> (switched, error) result
(** An [Off] signal starts [Waiting]. A signal that is on keeps its value.
    Whether the calling tab is open on the device is the caller's check. *)

val stop_signal :
  path:string -> account:Account_id.t -> Device_id.t -> Signal.signal -> (switched, error) result
(** The signal goes [Off] and its value is removed. *)

(** What a report carries for a signal the file keeps. Viewing is not here:
    it lives in memory. *)
type report =
  | Position of Operator_context_place_fit.judgement
  | Time_zone of Signal.time_zone
  | Presence of Signal.presence
  | Battery of Signal.battery
  | Network of Signal.network

type 'refusal recorded =
  | Recorded of device
  | Signal_off
  | Report_device_forgotten  (** Not there, or another account's. *)
  | Not_admitted of 'refusal  (** [admit] refused it: nothing was written. *)

val record :
  path:string -> account:Account_id.t -> Device_id.t -> report -> now:(unit -> float) ->
  admit:(Signal.signal -> (unit, 'refusal) result) -> ('refusal recorded, error) result
(** A position's value changes only when its fits do; a new accuracy alone
    moves [reported_at] and the accuracy.

    [admit] is the caller's report-number check, given the report's signal.
    It runs inside the file's turn, after the device and the signal are
    found on and before the write, so reports one tab sends in number order
    are written in that order. A report refused before [admit] spends no
    number; one whose save fails after it has spent its number, and the
    browser reads the value again and sends it with a new one. [admit] runs
    on a system thread: it takes no Eio lock and does no I/O.

    [now] is read in the same turn, after [admit]. *)
