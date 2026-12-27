(** Approved station notices, bookings and introduced originals.
    A reload publishes a whole list. Looking at the list and selecting a
    recording never repair files, write to the database or start audio. *)

module Laws = Radio_reel_laws
module Calendar = Radio_sounds_calendar

val kind_name : Laws.kind -> string
(** As it is published in the manifest. *)

type clip = private {
  title : string;
  notice : string;
  kind : Laws.kind;
  rule : Calendar.rule;
  first_label : string option;
  past_label : string option;  (** Approved dates, for boundaries outside local years. *)
  file : Radio_sounds_voice.t;
  sha256 : string;
  seconds : float;
  (** Measured audio duration. Prefer the verified gapless duration
      when it matches the published length. *)
  music_after : float option;
  whole_offset : bool;  (** The edition preserves a JSON integer in the manifest. *)
  original : string option;
  checked : Fs_compat.owned_regular_file_snapshot;
}

type t
val create : manifest:string -> folder:string -> t
(** [station-breaks.json] and the playback folder. Masters are in the
    [station-breaks] folder beside the list. *)

val refresh :
  t -> Radio_store.Database.t -> Radio_station.Config.t -> (unit, string) result
(** Run before taking the lock for a broadcast tick. A changed list or
    station schedule must pass a new check. Remember that a published
    list is required across a restart. Until a failed reload succeeds,
    no new recording from the library can start. *)

val repair : t -> Radio_sounds_voice.t -> (unit, string) result
(** Repair one missing or replaced playback file from its approved
    master outside the broadcast transaction. *)

val available : t -> Radio_sounds_voice.t -> bool option
(** [None] only for a name outside the station's namespace. *)

type view
val view : t -> Radio_station.Config.t -> view
val calendar : view -> Calendar.t
val clips : view -> clip list
(** In declaration order. Empty if the list has been suspended. *)

val in_use : t -> bool option
(** [None] until the first completed refresh attempt. [Some false] for
    an optional library that was checked and is absent. Interrupted
    supply still needs the editor's attention. *)

val installed : view -> bool
(** A validated, active library is installed. *)

val current : view -> bool
(** This is still the installed view, including a recorded interruption.
    A pending change of an active manifest needs a fresh read. *)

type forecast = private {
  interrupted : bool;
  stock : (clip * bool) list;
  (** The last known list and whether each entry has a verified copy
      or recoverable master. All entries are unavailable during an interruption. *)
}

val forecast : view -> (forecast option, string) result
(** Read-only. May check the master files. Call outside the station
    transaction after the first {!refresh} attempt. Before that attempt
    the initial empty library is suspended. [None] means a successful
    refresh found no library and the station has never required one. *)

type supply = private
  | Unpublished
  | Interrupted_supply
  | Available of { ready : bool; eligible : Yojson.Safe.t; expires_at : float option }

val counts : clip list -> Yojson.Safe.t
(** Counts by the same kinds used in the published manifest. *)

val supply : view -> channel:string -> at:float -> (supply, string) result
(** Only validated play copies whose entire recording fits its calendar
    window. A booked announcement does not supply an untimed gap.
    No repairs, writes or master reads. *)

val ready : view -> clip -> channel:string -> at:float -> (bool, string) result
(** The original list, file and calendar must still cover this start. *)

val continuing :
  view -> Radio_sounds_voice.t -> channel:string -> at:float -> seconds:float -> (bool, string) result
(** During a suspension, only an unrestricted station notice can finish. *)
