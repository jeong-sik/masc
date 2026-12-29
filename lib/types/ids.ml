(** MASC MCP Types - Newtypes (Prevent string mixups) *)

(** What every string-backed ID shares: the string itself, written as a JSON
    string. [Kind.kind] names the ID in the error [of_yojson] returns for a
    value that is not a JSON string. The signatures, with [t] abstract, are in
    [ids.mli]. *)
module String_id (Kind : sig
  val kind : string
end) =
struct
  type t = string
  let of_string s = s
  let to_string t = t
  let equal = String.equal
  let pp fmt t = Format.fprintf fmt "%s" t
  let to_yojson t = `String t
  let of_yojson = function
    | `String s -> Ok s
    | other ->
        Error
          (Printf.sprintf "Expected string for %s (received %s)" Kind.kind
             (Json_util.kind_name other))
end

let new_uuid_v4 () =
  let rng = Random.State.make_self_init () in
  Uuidm.v4_gen rng () |> Uuidm.to_string

(** Agent identifier - prevents mixing with task_id, file_path, etc. *)
module Agent_id = struct
  include String_id (struct let kind = "Agent_id" end)
  let generate () = new_uuid_v4 () |> of_string
end

(** Tool execution identifiers can meet in one workspace after independent
    worker starts. Their source clocks and local call counts can be equal. *)
module Execution_id = struct
  include String_id (struct let kind = "Execution_id" end)
  let generate () = of_string ("exec-" ^ Random_id.uuid_v7 ())
end

(** Turn reference. Canonical per-turn join key, derived
    deterministically from the [(trace_id, absolute_turn)] pair already
    recorded on {!Turn_record.t}. Serializes as ["<trace_id>#<absolute_turn>"]
    so keeper chat rows and board posts join on one stable value across
    reloads, with no mapping table. Distinct from {!Turn_id} (a
    thread-relative ["<thread>-turn-N"] label); the name collision is
    avoided on purpose. *)
module Turn_ref = Shared_types.Turn_ref

(** Turn identifier - individual turn within a thread *)
module Turn_id = String_id (struct let kind = "Turn_id" end)

(** Keeper identifier - deterministic UUIDv5 from namespace + name + path *)
module Keeper_id = struct
  include String_id (struct let kind = "Keeper_id" end)
  let generate ~name ~path =
    let input = Printf.sprintf "masc-keeper:%s:%s" name path in
    Uuidm.v5 Uuidm.ns_dns input |> Uuidm.to_string |> of_string
end
