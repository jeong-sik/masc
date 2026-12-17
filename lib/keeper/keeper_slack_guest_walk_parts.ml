module Conversation = Keeper_slack_guest_conversation

type guest_prompt = string

(* [render_prompt_template] refuses a prompt that is empty after trimming. *)
let load_guest_prompt () =
  Prompt_registry.render_prompt_template Prompt_names.keeper_slack_guest []
;;

let system_prompt ~guest_prompt ~persona =
  match String.trim persona with
  | "" -> guest_prompt
  | persona -> String.concat "\n\n" [ "<persona>\n" ^ persona ^ "\n</persona>"; guest_prompt ]
;;

let initial_messages exchanges =
  List.concat_map
    (fun ({ guest; keeper } : Conversation.exchange) ->
       [ Agent_core.Types.user_msg guest.text; Agent_core.Types.assistant_msg keeper.text ])
    exchanges
;;

let tagged tag text = Printf.sprintf "<%s>\n%s\n</%s>" tag text tag

(* Every text is escaped, so a guest who writes a tag closes none of these. *)
let event_text ~earlier ({ text; ts = _ } : Conversation.turn) =
  let said tag ({ text; ts = _ } : Conversation.turn) = tagged tag (String_util.escape_xml text) in
  let message = tagged "guest_message" (String_util.escape_xml text) in
  match earlier with
  | [] -> message
  | _ :: _ ->
    let earlier =
      List.concat_map
        (fun ({ guest; keeper } : Conversation.exchange) -> [ said "guest" guest; said "you" keeper ])
        earlier
      |> String.concat "\n"
    in
    String.concat "\n\n" [ tagged "earlier_messages" earlier; message ]
;;

let person_host ~engine_name =
  Runtime_account_access.person_keeper_of_engine_name engine_name
  |> Result.map (fun (owner, keeper_id) ->
    Keeper_turn_driver.Person_host { owner; keeper_id; engine_name })
;;

let operator_host ~keeper_name = Keeper_turn_driver.Operator_host { keeper_name }

module Walk = Keeper_isolated_walk
type walk_base = Walk.walk_base

let throwaway_keeper_name = Walk.throwaway_keeper_name Guest

let guest_walk_base ~base_path ~keeper_name ~walk_id =
  Walk.base (Slack_guests {base_path; keeper_name}) ~walk_id
;;

let leftover_walk_bases ~base_path ~keeper_name =
  Walk.leftover_walk_bases (Slack_guests {base_path; keeper_name})
;;

type removal_error = Keeper_isolated_walk.removal_error =
  | Config_dir_refused of string
  | Not_an_owned_directory of string
  | Io_failed of
      { path : string
      ; detail : string
      }

let removal_error_to_string = Walk.removal_error_to_string

type resolved_walk_base = Walk.resolved_walk_base

let resolve_walk_base = Walk.resolve_walk_base
let resolved_walk_base = Walk.resolved_walk_base
let canonical_walk_base = Walk.canonical_walk_base
let remove_config_folders = Walk.remove_config_folders
