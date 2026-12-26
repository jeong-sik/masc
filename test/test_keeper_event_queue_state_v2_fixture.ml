module Queue = Keeper_event_queue

module Persistence = Keeper_event_queue_persistence

(* The production peek, read back as the exact pending selection. *)
let select_ready ~now ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~now ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~now ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~now ~ready)
;;

(* Prompts moved from code into config/prompts; load them so keeper world event
   rows render a non-empty title and preview. Matches the other
   prompt-rendering tests. *)
let () =
  let prompt_dir =
    Filename.concat
      (match Sys.getenv_opt "DUNE_SOURCEROOT" with
       | Some root -> root
       | None -> Sys.getcwd ())
      "config/prompts"
  in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir

let require_ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let require_some label = function
  | Some value -> value
  | None -> Alcotest.failf "%s: expected Some" label
;;

let stimulus post_id arrived_at : Queue.stimulus =
  { post_id; urgency = Queue.Normal; arrived_at; payload = Queue.Bootstrap }
;;

let queue stimuli = List.fold_left Queue.enqueue Queue.empty stimuli

let post_ids queue =
  Queue.to_list queue |> List.map (fun (item : Queue.stimulus) -> item.post_id)
;;

let select ?(now = Unix.gettimeofday ()) state =
  select_ready ~now ~ready:(fun _ -> true) state
  |> require_some "pending selection"
;;

let with_temp_dir prefix f =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote path)))
    (fun () -> f path)
;;

let with_state_change_observer observer f =
  Persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> observer ());
  Fun.protect
    ~finally:(fun () -> Persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ()))
    f
;;
