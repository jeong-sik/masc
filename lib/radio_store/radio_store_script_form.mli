type target = { id : string; revision : int }
val target : Radio_store_fields.fields -> (target, string) result

val optional :
  (string -> Yojson.Safe.t -> ('a, string) result) -> Radio_store_fields.fields ->
  string -> ('a option, string) result
(** A supplied value, even null, must pass its reader. *)

val input_length : string -> (unit, string) result
(** The submitted text before expanding titles or folding whitespace. *)

val guest_words : string -> (string, string) result
val aside : words:string -> Radio_store_copy.aside -> (Radio_store_copy.aside, string) result
(** A reply and its aside share the same allowance, including on revision. *)

val spoken : Radio_store_copy.t -> string -> (string, string) result
(** Limit the input before folding lines, then check the spoken words
    against the role of the original script. *)

val private_note : string -> (string, string) result
val reflection : Radio_store_fields.fields -> (Radio_store_copy.reflection, string) result
val listening_cue : string -> (string, string) result

type 'source dated
(** A source whose day is a day, but perhaps one that has yet to come. *)

type references = {
  report : Radio_store_copy.report dated option;
  checked : Radio_store_copy.checked dated list option;
  (** An empty list takes away what the draft had. [None] leaves it alone. *)
}

val references : Radio_store_fields.fields -> (references, string) result
val supplied : references -> bool

val by : today:Radio_store_date.t -> 'source dated -> ('source, string) result
(** Use the station's date inside the writer, including at local midnight. *)

val eligible :
  scripted:bool -> needs_report:bool ->
  Radio_store_copy.report option -> Radio_store_copy.checked list -> (unit, string) result
(** Private sources stay with the script, even when it invites a guest.
    Only a published panel report can open a topic that requires one, and it
    may name others beside it. *)
