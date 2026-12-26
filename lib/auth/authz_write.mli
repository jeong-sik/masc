(** Writing one record of the authorization log for whoever is acting: draw its
    id, build its body, and commit it to the zone. A module that writes one
    record under an id of its own drawing does it here, so an id is drawn again
    and a failure is reported the same way for all of them. *)

type error =
  | Id_not_drawn of Authz_id.error  (** [draw] gave a value that is not an id. *)
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error
      (** The zone says what it wrote. [Refused] is the reason of the state,
          and nothing was written. *)

(** For an answer to a person, as {!Authz_zone.error_to_string} is. *)
val error_to_string : error -> string

(** The reason in full, as {!Authz_zone.error_detail} gives that of a commit
    that failed. It can name paths of the server, so it is for the log of the
    server and not for an answer to a person. *)
val error_detail : error -> string

(** What an answer to a person turns on. *)
type cause =
  | State_refused of Authz_state.refusal
  | Not_built  (** The record this server made is wrong: a bug here. *)
  | Zone_unavailable  (** The store or the log does not take a record now. *)

val zone_cause : Authz_zone.error -> cause
val cause : error -> cause

(** How many ids are drawn before the last one is used as it is. *)
val attempts : int

(** An id that [taken] names is drawn again. After {!attempts} draws the last
    one goes to the zone all the same, which refuses it as used. *)
val draw_id
  :  draw:(unit -> string)
  -> of_string:(string -> ('id, Authz_id.error) result)
  -> taken:('id -> bool)
  -> ('id, error) result

val commit
  :  Authz_zone.t
  -> author:Authz_records.Author.t
  -> kind:Authz_record.Kind.t
  -> (Authz_body.t, Authz_body.error) result
  -> (Authz_zone.committed, error) result

(** {!commit}, with the final check of {!Authz_zone.commit_if}: [guard] reads the
    state the record lands on, inside the locks of the zone. [Ok (Error reason)]
    is its refusal, and nothing was written. *)
val commit_if
  :  Authz_zone.t
  -> guard:(Authz_state.t -> at_ms:int -> (unit, 'reason) result)
  -> author:Authz_records.Author.t
  -> kind:Authz_record.Kind.t
  -> (Authz_body.t, Authz_body.error) result
  -> ((Authz_zone.committed, 'reason) result, error) result

(** {!commit}, for a caller that reads nothing of what was committed. *)
val write
  :  Authz_zone.t
  -> author:Authz_records.Author.t
  -> kind:Authz_record.Kind.t
  -> (Authz_body.t, Authz_body.error) result
  -> (unit, error) result

(** {!write}, for a record that the state takes and that is not always written:
    one from the log of an earlier version that nobody writes any more, or one
    that says something only in some states ({!Authz_permission_set.attach}).
    [refused] reads the state the record lands on, once the state took the
    record, and its refusal is told as one of the state:
    [Commit_failed (Refused _)], and nothing was written. *)
val write_unless
  :  Authz_zone.t
  -> refused:(Authz_state.t -> Authz_state.refusal option)
  -> author:Authz_records.Author.t
  -> kind:Authz_record.Kind.t
  -> (Authz_body.t, Authz_body.error) result
  -> (unit, error) result
