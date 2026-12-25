(** What [masc_sandbox_old_volumes] is asked and what it answers, for
    {!Keeper_microvm_old_volume_removal}. *)

type request =
  | Report
  | Delete of string list
  | Workspace_gone of
      { volume : string
      ; workspace : string
      }

val request_of_args : Yojson.Safe.t -> (request, string) result
(** One of the three. Arguments of two of them together are an [Error], and
    nothing is deleted. *)

val listing_to_json :
  on_disk:(string -> (int, string) result) ->
  Keeper_microvm_old_volume_removal.listing ->
  Yojson.Safe.t
(** [on_disk] is how many bytes a volume takes. When it cannot be read the size
    is null, which keeps nothing from being deleted. *)

val deletion_to_json :
  (string * Keeper_microvm_old_volume_removal.outcome) list -> Yojson.Safe.t
