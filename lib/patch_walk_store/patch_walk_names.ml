module L = Patch_walk_laws

let walk_tool_name = function
  | L.Web_search -> "masc_web_search"
  | L.Browser_look -> "browser_look"

(* Read back through the laws' list of tools, so a tool the laws add is
   readable as soon as it has a name. *)
let walk_tool_of_name name =
  List.find_opt (fun tool -> String.equal (walk_tool_name tool) name) L.all_walk_tools

(* The laws list neither the memory modes nor the reasons of a block, so those
   two lists are here, and each reader goes through its list. *)
let all_memory_modes = [ L.Memory_none; L.Memory_digest ]

let memory_name = function
  | L.Memory_none -> "none"
  | L.Memory_digest -> "digest"

let memory_of_name name =
  List.find_opt (fun mode -> String.equal (memory_name mode) name) all_memory_modes

let all_block_reasons =
  [ L.Private_record; L.Another_person; L.Secret; L.Internal_id; L.Off_instructions ]

let block_reason_name = function
  | L.Private_record -> "private_record"
  | L.Another_person -> "another_person"
  | L.Secret -> "secret"
  | L.Internal_id -> "internal_id"
  | L.Off_instructions -> "off_instructions"

let block_reason_of_name name =
  List.find_opt
    (fun reason -> String.equal (block_reason_name reason) name)
    all_block_reasons

(* The laws list no values of the types below, so each reader names every
   value its type has. The round trip of every value is a test. *)

let failure_name = function
  | L.Runtime_refused -> "runtime_refused"
  | L.Walk_error -> "walk_error"
  | L.Review_runtime_refused -> "review_runtime_refused"
  | L.Review_error -> "review_error"
  | L.Review_no_verdict -> "review_no_verdict"
  | L.Review_many_verdicts -> "review_many_verdicts"
  | L.Input_too_large _ -> "input_too_large"
  | L.Provider_held _ -> "provider_held"
  | L.Model_stopped _ -> "model_stopped"

type 't named_failure =
  | Complete of 't L.failure
  | Needs_size of (L.size_refusal -> 't L.failure)
  | Needs_time of ('t -> 't L.failure)
  | Needs_stop of (L.model_stop -> 't L.failure)

let failure_of_name = function
  | "runtime_refused" -> Some (Complete L.Runtime_refused)
  | "walk_error" -> Some (Complete L.Walk_error)
  | "review_runtime_refused" -> Some (Complete L.Review_runtime_refused)
  | "review_error" -> Some (Complete L.Review_error)
  | "review_no_verdict" -> Some (Complete L.Review_no_verdict)
  | "review_many_verdicts" -> Some (Complete L.Review_many_verdicts)
  | "input_too_large" -> Some (Needs_size (fun size -> L.Input_too_large size))
  | "provider_held" -> Some (Needs_time (fun until -> L.Provider_held until))
  | "model_stopped" -> Some (Needs_stop (fun stop -> L.Model_stopped stop))
  | _ -> None

let without_time = function
  | L.Runtime_refused -> L.Runtime_refused
  | L.Walk_error -> L.Walk_error
  | L.Review_runtime_refused -> L.Review_runtime_refused
  | L.Review_error -> L.Review_error
  | L.Review_no_verdict -> L.Review_no_verdict
  | L.Review_many_verdicts -> L.Review_many_verdicts
  | L.Input_too_large size -> L.Input_too_large size
  | L.Provider_held _ -> L.Provider_held ()
  | L.Model_stopped stop -> L.Model_stopped stop

let size_refusal_name = function
  | L.Size_context_overflow -> "context_overflow"
  | L.Size_body_refused -> "body_refused"

let size_refusal_of_name = function
  | "context_overflow" -> Some L.Size_context_overflow
  | "body_refused" -> Some L.Size_body_refused
  | _ -> None

let model_stop_name = function
  | L.Stop_output_limit -> "output_limit"
  | L.Stop_withheld -> "withheld"
  | L.Stop_repeating -> "repeating"

let model_stop_of_name = function
  | "output_limit" -> Some L.Stop_output_limit
  | "withheld" -> Some L.Stop_withheld
  | "repeating" -> Some L.Stop_repeating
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
