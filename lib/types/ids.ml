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

(** A string ID minted as ["<prefix>-<ms>-<seq>"]. Every application of the
    functor owns its counter. [Atomic.fetch_and_add] returns the
    pre-increment value in one step, so two fibers in the same millisecond
    cannot read the same counter value and mint the same ID, as an [incr]
    followed by a [get] would let them. *)
module Sequenced_id (Spec : sig
  val kind : string
  val prefix : string
end) =
struct
  include String_id (Spec)
  let counter = Atomic.make 0
  let generate () =
    let timestamp = int_of_float (Time_compat.now () *. 1000.0) in
    let seq = (Atomic.fetch_and_add counter 1 + 1) land 0xFFFF in
    Printf.sprintf "%s-%d-%04x" Spec.prefix timestamp seq
end

let new_uuid_v4 () =
  let rng = Random.State.make_self_init () in
  Uuidm.v4_gen rng () |> Uuidm.to_string

(** Agent identifier - prevents mixing with task_id, file_path, etc. *)
module Agent_id = struct
  include String_id (struct let kind = "Agent_id" end)
  let generate () = new_uuid_v4 () |> of_string
end

(** Task identifier - prevents mixing with agent_id, etc. *)
module Task_id = Sequenced_id (struct
  let kind = "Task_id"
  let prefix = "task"
end)

(** Tool execution identifier — canonical join key. One mint
    per tool execution at the dispatch boundary; every store that
    records the execution carries the same value. *)
module Execution_id = Sequenced_id (struct
  let kind = "Execution_id"
  let prefix = "exec"
end)

(** Turn reference. Canonical per-turn join key, derived
    deterministically from the [(trace_id, absolute_turn)] pair already
    recorded on {!Turn_record.t}. Serializes as ["<trace_id>#<absolute_turn>"]
    so keeper chat rows and board posts join on one stable value across
    reloads, with no mapping table. Distinct from {!Turn_id} (a
    thread-relative ["<thread>-turn-N"] label); the name collision is
    avoided on purpose. *)
module Turn_ref = Shared_types.Turn_ref

(** Thread identifier - conversation thread ID *)
module Thread_id = Sequenced_id (struct
  let kind = "Thread_id"
  let prefix = "thread"
end)

(** Turn identifier - individual turn within a thread *)
module Turn_id = struct
  include String_id (struct let kind = "Turn_id" end)
  let generate ~thread_id ~seq = Printf.sprintf "%s-turn-%04d" thread_id seq
end

(** Keeper identifier - deterministic UUIDv5 from namespace + name + path *)
module Keeper_id = struct
  include String_id (struct let kind = "Keeper_id" end)
  let generate ~name ~path =
    let input = Printf.sprintf "masc-keeper:%s:%s" name path in
    Uuidm.v5 Uuidm.ns_dns input |> Uuidm.to_string |> of_string
end

(** Credential identifier - random UUIDv4 *)
module Credential_id = struct
  include String_id (struct let kind = "Credential_id" end)
  let generate () = new_uuid_v4 () |> of_string
end
