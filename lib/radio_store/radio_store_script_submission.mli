(** Presenters submit a script of this programme to the patch inside the
    queue writer that checked their connection and their view of the show. *)

type desk = {
  actions : Radio_store_script_actions.desk;
  outputs : string list;
  limits : bool; (** Whether the station limits repeat plays on this channel. *)
  question : Radio_store_script.kept -> (Radio_store_script_verdict.question, string) result;
  (** What the patch is asked about this script. *)
  origin : Radio_store_copy.song -> (Radio_store_copy.offer option, string) result;
  follow : Radio_store_copy.presenter -> reply:string -> (unit, Radio_store_command.trouble) result;
  music :
    Radio_store_copy.song -> reserve:bool -> planned:bool -> for_request:bool ->
    (unit, Radio_store_command.trouble) result;
  (** Check the guest turn on every new pick. When [reserve] is true,
      check the next song and rotation. When [planned] is true check
      the music breaks still in review or queued in this show. For a
      listener's request ([for_request]) only another listener's song
      stands in the way. The presenter's own pick airs after it. *)
}

type outcome = No_review | Repeated of Yojson.Safe.t | Filed of Yojson.Safe.t

val check_song_slot :
  Radio_store_database.t -> Radio_store_clock.context -> ?except:string -> Radio_store_copy.t ->
  (unit, Radio_store_command.trouble) result
(** Check a new or returning song before writing the version or opening
    another round. [except] is the draft being resubmitted. *)

val unreserved :
  Radio_store_database.t -> desk -> channel:string -> listener:string option ->
  (unit, Radio_store_command.trouble) result
(** After checking the listener request itself, check all outstanding
    promises on the channel, including approved copy without audio. *)

val present :
  Radio_store_database.writing -> Radio_store_clock.context -> desk:desk ->
  author:string -> delivery:Radio_station.Config.delivery -> consent:bool -> request_choice_id:string option ->
  mark_effect:(unit -> unit) -> fits:(Yojson.Safe.t -> bool) ->
  words:string -> reflection:Radio_store_copy.reflection option -> Radio_store_copy.presenter ->
  (outcome, Radio_store_command.trouble) result
(** Supply the authenticated presenter and a checked proposal, including
    permission to quote, the invitation and any report. [request_choice_id]
    is the presenter's explicit selection for a live written request. Recheck the
    channel, assignment, source of the music and previous exchange in
    the writer. [No_review] leaves live microphone checks to the caller.
    [Repeated] is the existing receipt. The same words are asked about again
    when nobody could judge them. Wake the sender on [Filed] after
    commit. Propagate all failures to [Command.in_one_piece]. *)
