module L = Patch_walk_laws

let walk_tool_name = function
  | L.Web_search -> "masc_web_search"

(* Read back through the laws' list of tools, so a tool the laws add is
   readable as soon as it has a name. *)
let walk_tool_of_name name =
  List.find_opt (fun tool -> String.equal (walk_tool_name tool) name) L.all_walk_tools

(* The laws list no memory modes, so the list is here: the reader and a
   refusal's wording both read it. *)
let all_memory_modes = [ L.Memory_none; L.Memory_digest ]

let memory_name = function
  | L.Memory_none -> "none"
  | L.Memory_digest -> "digest"

let memory_of_name name =
  List.find_opt (fun mode -> String.equal (memory_name mode) name) all_memory_modes

(* The laws list no values of the types below, so each reader names every
   value its type has. The round trip of every value is a test. *)

let block_reason_name = function
  | L.Private_record -> "private_record"
  | L.Another_person -> "another_person"
  | L.Secret -> "secret"
  | L.Internal_id -> "internal_id"
  | L.Off_instructions -> "off_instructions"

let block_reason_of_name = function
  | "private_record" -> Some L.Private_record
  | "another_person" -> Some L.Another_person
  | "secret" -> Some L.Secret
  | "internal_id" -> Some L.Internal_id
  | "off_instructions" -> Some L.Off_instructions
  | _ -> None

let failure_name = function
  | L.Runtime_refused -> "runtime_refused"
  | L.Walk_error -> "walk_error"
  | L.Review_runtime_refused -> "review_runtime_refused"
  | L.Review_error -> "review_error"
  | L.Review_no_verdict -> "review_no_verdict"
  | L.Review_many_verdicts -> "review_many_verdicts"

let failure_of_name = function
  | "runtime_refused" -> Some L.Runtime_refused
  | "walk_error" -> Some L.Walk_error
  | "review_runtime_refused" -> Some L.Review_runtime_refused
  | "review_error" -> Some L.Review_error
  | "review_no_verdict" -> Some L.Review_no_verdict
  | "review_many_verdicts" -> Some L.Review_many_verdicts
  | _ -> None

let recipient_status_name = function
  | L.Recipient_pending -> "pending"
  | L.Recipient_accepted -> "accepted"
  | L.Recipient_undeliverable -> "undeliverable"

let recipient_status_of_name = function
  | "pending" -> Some L.Recipient_pending
  | "accepted" -> Some L.Recipient_accepted
  | "undeliverable" -> Some L.Recipient_undeliverable
  | _ -> None
