(** A patch whose tool cable takes a Keeper's calls, and a host that stands in
    for the models that judge them. *)

val patch_id : string
val cable_id : string

val patch :
  ?enabled:bool ->
  ?takes:string ->
  ?gate:string ->
  ?judge:string ->
  ?instructions:string ->
  keeper:string ->
  unit ->
  string
(** The file of an operator's patch. [takes] is the filter of its cable, as
    [effect:persists]; without it the cable is for every kind of call. [gate] is
    the cable's condition. [judge] is ["first-judge"] or ["second-judge"], the
    judges it declares, both with [instructions]. The first judges when none is
    given. *)

val write : base_path:string -> ?file:string -> string -> unit
(** Puts a text in the workspace's patch folder, as the file of {!patch_id} or
    as [file]. *)

type heard =
  { mutable judged : (string * string) list
        (** The turn and the call that a judge was shown each time, newest
            first. *)
  ; mutable tells_place : bool list
        (** Whether each of these calls was said to tell its place. *)
  ; mutable tells_results : bool list
        (** Whether each of these turns was said to hold what its calls gave back. *)
  ; mutable ends : string list
        (** What the passage record was told of each taken call, newest first:
            [ran], [asked a person], [waited already], [queue unread] or
            [stopped]. *)
  }

val lets_run : Masc.Keeper_gate_cable.judgment
val stops : note:string -> Masc.Keeper_gate_cable.judgment

val shown : heard -> string -> Yojson.Safe.t
(** A field of the newest call that a judge was shown: [tool], [effect],
    [arguments] or [refused_by_person]. *)

val with_host :
  ?closed:(unit -> Patchbay_passage.not_delivered option) ->
  (unit -> Masc.Keeper_gate_cable.judgment) ->
  (heard -> 'a) ->
  'a
(** Answers the Gate while the function runs. [closed] is asked at each reading
    of a cable that takes the call; without it every cable is open. *)
