(** What both exports of the Keeper knowledge evaluation share (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5): the Keeper
    they read, its turn log and its commit log. The exports are
    {!Keeper_knowledge_units} and {!Keeper_knowledge_received}. Their rows
    hold conversation content, so their files belong in the operator's
    private evaluation directory, never in the repository. *)

open Masc
open Keeper_knowledge_json
module Turn_log = Keeper_turn_log
module Turn_store = Keeper_turn_log_store


type place =
  { config : Workspace.config
  ; keeper : string
  ; turns_path : string
  }

let place ~config ~keeper =
  { config
  ; keeper
  ; turns_path =
      Turn_store.path_for_keepers_dir ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper
  }
;;

(* The blocks that carry the Keeper's own memory into a turn. Every
   constructor is listed so a new block needs a decision here. The personal
   facts a connector adds to [Dynamic_context] are also the Keeper's memory,
   but the capture leaves them out, so the baseline cannot see them (RFC
   §5.1). *)
let is_memory_block : Prompt_block_id.t -> bool = function
  | Memory_os_recall | Librarian_working_context | Recalled_memory | Recalled_memory_status ->
    true
  | Keeper_instructions
  | Dynamic_context
  | Active_goals
  | Direct_input_source
  | Completion_authority
  | Goals_awaiting_proof
  | Constitution_amendments
  | Temporal_summary
  | Operator_note
  | Skill_compositions
  | Arrived_stimuli
  | Meter -> false
;;

let log_start turns_path =
  match Turn_store.read_start turns_path with
  | Error error -> Error (Turn_store.read_error_to_string error)
  | Ok None -> Error ("no turn log at " ^ turns_path)
  | Ok (Some start) -> Ok start
;;

let commit_log_path place =
  Librarian_log_store.path_for_keepers_dir
    ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:place.config.base_path)
    ~keeper_id:place.keeper
;;
