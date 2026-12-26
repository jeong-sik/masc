(** Approved station notices, bookings and introduced originals.
    A reload publishes a whole list. Looking at the list and selecting a
    recording never repair files, write to the database or start audio. *)

module Laws = Radio_reel_laws
module Calendar = Radio_sounds_calendar

type clip = private {
  title : string;
  notice : string;
  kind : Laws.kind;
  rule : Calendar.rule;
  file : Radio_sounds_voice.t;
  sha256 : string;
  seconds : float;
  (** Measured audio duration. Prefer the verified gapless duration
      when it matches the published length. *)
  music_after : float option;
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

val ready : view -> clip -> channel:string -> at:float -> (bool, string) result
(** The original list, file and calendar must still cover this start. *)

val continuing :
  view -> Radio_sounds_voice.t -> channel:string -> at:float -> seconds:float -> (bool, string) result
(** During a suspension, only an unrestricted station notice can finish. *)
