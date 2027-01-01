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

type citation
val reference : Radio_store_fields.fields -> (citation option, string) result
val citation : today:Radio_store_date.t -> citation -> (Radio_store_copy.citation, string) result
(** Use the station's date inside the writer, including at local midnight.
    This private reference is never fetched by the station. *)

val eligible :
  scripted:bool -> needs_report:bool -> Radio_store_copy.citation option -> (unit, string) result
(** A private reference stays with the script, even when it invites a guest.
    Only a published panel report can open a topic that requires one. *)
