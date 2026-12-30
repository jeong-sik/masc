(** Values on one collection's input cables. The original question is
    present only if it was explicitly connected. Only the IDs of missing inputs reach a model.
    Their causes remain in the execution record. Replies retain their relative cable order. *)
type response =
  | Text of Panel_types.panel_answer
  | Analysis of string * Panel_attribution.checked

type t = {
  question : string option;
  replies : response list;
  missing : Panel_types.missing_input list;
}

val reference : response -> Panel_types.seat
val response_json : response -> Yojson.Safe.t
val to_yojson : t -> Yojson.Safe.t
(** The input visible to a subsequent ordinary call or comparison. *)

val scope : t -> Panel_attribution.scope
(** The original answers and checked citations available to this comparison. *)
