(** A receipt from the preparation that produced a request. A retry
    can have the same Keeper, turn, blocks and clock as its predecessor. *)
type t =
  | Legacy_prompt_link
  | No_prompt_receipt
  | Prompt_receipt of Agent_core_sha256.t

val of_receipt : Agent_core_sha256.t option -> t
(** A new writer either knows the receipt or explicitly lacks one. *)

val fields : t -> (string * Yojson.Safe.t) list
val of_json : Yojson.Safe.t -> (t, string) result
(** Decode a present [prompt_capture_id]. Only an absent field on an
    earlier row can mean [Legacy_prompt_link]. *)
