(** A presenter can be absent over several station recordings. The
    playout sequence identifies the break. Receipts belong to one
    signal id even across restarts and wiring changes. *)

type t

val scope : Radio_store_database.t -> channel:string -> host:string -> programme:string -> (t, string) result
(** Includes the first outstanding presenter script or the last one
    submitted. A rewrite is a new request. Ignore guest and news copy. *)

val key : t -> string -> string
(** Scope a deduplication key to this version of the presenter's words. *)

val microphone : t -> string
(** Key of the durable wait for the presenter after a song. *)

type anchor = Clip of string | Gap of string
val gap : slot:int -> last:string option -> anchor

val reminder_key : string -> string
val report_key : string -> string
(** Both keys name the original call id. *)

val name : t -> anchor -> string
(** A clip id, or the last audible start when nothing plays. *)

type call = { name : string; id : string; since : float }

val placed :
  Radio_store_database.t -> t -> Radio_signals_laws.kind -> string ->
  (Radio_store_signal.kept option, string) result
(** The original wire and receipt of a named, revision-scoped cue. *)

val in_gap : Radio_store_database.t -> t -> string -> (call option, string) result
(** A call made in silence after the named sound, even before a restart. *)

val recover : Radio_store_database.t -> t -> (call option, string) result
(** Walk back through actual starts to the first unanswered call of
    this break. A skipped standby recording belongs to it only when
    a colleague's bulletin immediately took over at the cut. Ignore
    a signal naming a different clip or presenter. The newest replacement
    keeps the receipt. Read in the same snapshot as {!scope}. *)

val current : Radio_store_database.t -> t -> anchor -> (call option, string) result
(** Prefer the current gap's own call, then follow actual starts back
    through station recordings. Never resume or change a signal. *)

val uncovered :
  Radio_store_database.t -> t -> string -> (Radio_store_signal.kept option, string) result
(** No older absence is due when a later song cue reached the presenter. *)

val reconcile :
  Radio_store_database.writing -> t -> call ->
  (Radio_store_signal.kept option * bool, string) result
(** Resume a suspended absence in the same script revision without
    resetting its attempts, id, return line or next retry. The flag
    wakes the sender after commit. *)

val reminder_due : Radio_store_signal.kept -> delay:int -> now:float -> (bool, string) result
(** Delay in seconds from the actual delivery receipt. A disabled
    reminder or a call without its receipt cannot be due. *)

type next =
  | Quiet
  | Ask of float option  (** Keep the earlier beginning when replacing a call. *)
  | Keep of call
  | Remind of call * Radio_store_signal.kept  (** Use this receipt's wire and call id. *)

val follow :
  Radio_store_database.writing -> t -> anchor:anchor -> known:call option ->
  since:float option -> after_song:bool -> delay:int -> now:float -> (next * bool, string) result
(** Resolve the single absence at this cut, from a committed call or
    from the station's records after a restart. [after_song] records
    an advance wait that still needs its first call after the song.
    The gap's own request takes precedence over older recordings.
    A delivered song cue can settle an earlier call without suppressing
    a different gap's first call.
    Send any request in the same transaction. Wake the sender only
    after commit if this operation resumed a suspended call. *)
