(** The songs the team would like for one show, in order.
    They neither reserve a recording nor change its review status. *)

type request

val request : Yojson.Safe.t -> (request, Radio_store_command.trouble) result

val wanted : Radio_store_database.t -> Radio_store_briefs.slot -> (string list, string) result
(** Only this team's list. A different host or assignment leaves it behind. *)

type ready =
  Radio_store_database.t -> Radio_station.Config.t -> channel:string -> now:float ->
  (Radio_station.Track.t list, string) result
(** The reserve desk's reviewed and playable songs for this channel
    without a presenter's introduction. Rotation still applies on air. *)

val for_show :
  Radio_store_database.t -> Radio_store_briefs.slot -> (Yojson.Safe.t list, string) result
(** The team's ordered list without consulting the automation pool. *)

val for_hours :
  Radio_store_database.t -> channel:string -> start:int -> past:int -> (Yojson.Safe.t list, string) result
(** What the team left for these hours, whoever presented them in the end. *)

val for_editor :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_store_briefs.slot ->
  ready:ready -> now:float -> (Yojson.Safe.t list, string) result
(** Include the reasons, who chose each recording and whether it can play
    without a presenter. No change to the programme or the outbox. *)

val invoke :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  outputs:string list -> ready:ready -> actor:string option -> now:(unit -> float) ->
  fits:(Yojson.Safe.t -> bool) -> mark_effect:(unit -> unit) -> request ->
  (Yojson.Safe.t, Radio_store_command.trouble) result
(** Replace one show's list, or remove it with an empty list. Recheck
    authority, the team's revision, all the songs and the reply size
    under the writer lock before marking an effect. Saving the same
    ordered choices again preserves their timestamp and refreshes playback
    eligibility in the reply. [None] is the authenticated station operator. *)
