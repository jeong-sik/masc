(* [all] is derived in constructor order, the order the runtime file editor
   and the route error list use. *)
type t =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser
  | Librarian_memory
  | Workspace_memory_curator
  | Workspace_memory_reader
[@@deriving enumerate]

let run_identity = function
  | Librarian -> Lane_run_identity.Librarian
  | Hitl_auto_judge -> Lane_run_identity.Hitl_auto_judge
  | Board_attention -> Lane_run_identity.Board_attention
  | Verifier -> Lane_run_identity.Verifier
  | Candle_appraiser -> Lane_run_identity.Candle_appraiser
  | Librarian_memory -> Lane_run_identity.Librarian_memory
  | Workspace_memory_curator -> Lane_run_identity.Workspace_memory_curator
  | Workspace_memory_reader -> Lane_run_identity.Workspace_memory_reader
;;

let to_id lane = Lane_run_identity.to_id (run_identity lane)

let equal (left : t) (right : t) = left = right

(* Read back through [to_id], so no id is spelled a second time. *)
let of_id id = List.find_opt (fun lane -> String.equal (to_id lane) id) all

(* The Librarian keeps each HTTP slot's size fact for the output reserve its
   requests carry (RFC librarian-call-only-proposes §7.4). Without a declared
   reserve a request carries a provider default no lane value can name, so a
   fact could outlive a change of it. *)
let states_output_limit = function
  | Librarian_memory -> true
  | Librarian | Hitl_auto_judge | Board_attention | Verifier | Candle_appraiser
  | Workspace_memory_curator | Workspace_memory_reader -> false
;;

(* Each question of the reader carries every shared memory its Keeper may read,
   hundreds of thousands of tokens in a busy workspace. Which model takes that
   is the operator's choice, so no default order starts it. *)
let on_by_default = function
  | Workspace_memory_reader -> false
  | Librarian | Hitl_auto_judge | Board_attention | Verifier | Candle_appraiser
  | Librarian_memory | Workspace_memory_curator -> true
;;

type obligation =
  | Required
  | Optional

(* Board attention candidates persist before any model call and never expire,
   so without this lane no Board post between Keepers is ever judged. HITL auto
   judge was required before this list moved here; the reason is not recorded
   in the code. *)
let obligation = function
  | Board_attention | Hitl_auto_judge -> Required
  | Librarian | Verifier | Candle_appraiser | Librarian_memory | Workspace_memory_curator
  | Workspace_memory_reader -> Optional
;;

type caller_lane =
  | Interactive_chat
  | Keeper_work
  | Lane_addon
  | Standalone of t

(* One handle for the lifetime of each lane. A fresh handle for every
   Keeper or walk would let a busy producer multiply its turns. *)
let admission : caller_lane ->
    Llm_provider.Admission_class.t * Llm_provider.Slot_scheduler.background_flow option =
  let background () =
    Llm_provider.Admission_class.Background, Some (Llm_provider.Slot_scheduler.create_background_flow ())
  in
  let librarian = background () and memory = background () and curator = background () in
  function
  | Interactive_chat -> Priority, None
  | Standalone Librarian -> librarian
  | Standalone Librarian_memory -> memory
  | Standalone Workspace_memory_curator -> curator
  | Keeper_work | Lane_addon
  | Standalone (Verifier | Hitl_auto_judge | Board_attention | Candle_appraiser
               | Workspace_memory_reader) -> Standard, None
;;

let admission_class_of_caller caller = fst (admission caller)
let admission_class lane = admission_class_of_caller (Standalone lane)

let required_ids =
  List.filter_map
    (fun lane ->
       match obligation lane with
       | Required -> Some (to_id lane)
       | Optional -> None)
    all
;;
