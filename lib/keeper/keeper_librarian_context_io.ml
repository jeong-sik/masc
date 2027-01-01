module Context = Keeper_librarian_context
module Readership = Keeper_librarian_context_readership
module References = Set.Make (String)

let execution_basis = Keeper_execution_basis.capture

let board_source_withheld = "Board queue source withheld pending authorized routing/readership"
let undecodable_source_withheld = "Retained event source no longer decodes"

type captured =
  { input : Context.input
  ; pending_queue_empty : bool
  ; stored_version : Context.version option
  ; stored_has_pockets : bool
  }

let pending_chats ~base_path ~keeper_name =
  let path = Keeper_chat_operation_store.path_for_keeper
      ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path) ~keeper_name in
  Keeper_chat_operation_inspection.inspect_pending_inputs ~path

let sources_departed ~base_path ~keeper_name (input : Context.input) =
  match input.sources, input.unavailable with
  | [], _ | _ :: _, _ :: _ -> false
  | sources, [] ->
      let original = List.fold_left (fun refs (source : Context.source) ->
        References.add source.reference refs) References.empty sources in
      let captured (source : Context.source) = References.mem source.reference original in
      (* Check the raw queues. A row hidden by a readership or routing
         decision is still present, regardless of how the next pass sees it. *)
      match Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name with
      | Error _ -> false
      | Ok events ->
          not (List.exists (fun event -> captured (Context.source_of_event event)) events)
          && match pending_chats ~base_path ~keeper_name with
             | Ok (Some chats) ->
                 not (List.exists (fun chat -> captured (Context.source_of_chat chat)) chats)
             | Ok None | Error _ -> false

let capture_with_queue_state ~base_path ~keepers_dir ~keeper_name =
  let before = execution_basis ~base_path ~keeper_name in
  let failures = ref [] in
  let withheld_reasons = ref [] in
  let withhold reason = withheld_reasons := reason :: !withheld_reasons in
  let note = function
    | Readership.Board_source_unreadable -> withhold board_source_withheld
    | Event_source_undecodable -> withhold undecodable_source_withheld
    | Invalid_event_time -> withhold "Nonfinite event timestamp"
    | Invalid_verdict -> withhold "Invalid Task verdict"
    | Superseded_rejection -> withhold "Superseded Task rejection"
    | Schedule_superseded -> withhold "Schedule is no longer current"
    | Schedule_history_unavailable ->
      failures := "Schedule history unavailable" :: !failures
    | Rejection_authority_unavailable ->
      (* This is an incomplete read. A partial projection cannot authorize
         dropping the missing evidence from stored working context. *)
      failures := "Task rejection authority unavailable" :: !failures
  in
  let reader = Readership.reader ~base_path ~keeper_name in
  let events_raw_empty, events =
    match Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name with
    | Ok selections ->
      let raw_empty = selections = [] in
      let filtered =
        selections
        |> List.filter (fun (selection : Keeper_event_queue_state.pending_selection) ->
          match Readership.check_selection reader selection with
          | Ok () -> true
          | Error reason -> note reason; false)
        |> List.map Context.source_of_event
      in
      raw_empty, filtered
    | Error detail -> failures := ("events: " ^ detail) :: !failures; false, []
  in
  (* A single read-only SQLite snapshot includes queued and running original
     inputs. It cannot chase a growing/reordered cursor, claim a row, or wait
     for the Owner mailbox. Running questions remain unresolved context. *)
  let chats_raw_empty, chats =
    match pending_chats ~base_path ~keeper_name with
    | Ok (Some chat_operations) ->
      chat_operations = [], List.map Context.source_of_chat chat_operations
    | Ok None -> failures := "chat store not yet available" :: !failures; false, []
    | Error error ->
      failures := Keeper_chat_operation_store.error_to_string error :: !failures; false, []
  in
  let stored_version, stored_has_pockets, previous =
    match Context.read_for_update ~keepers_dir ~keeper_id:keeper_name with
    | Ok snapshot ->
      let version = Option.map Context.version snapshot in
      let has_pockets =
        match snapshot with
        | Some (s : Context.snapshot) -> s.pockets <> []
        | None -> false
      in
      let filtered =
        Option.map (fun (snapshot : Context.snapshot) ->
          let shown, withheld = Readership.shown reader snapshot in
          List.iter note withheld;
          shown) snapshot
      in
      version, has_pockets, filtered
    | Error detail -> failures := ("previous context: " ^ detail) :: !failures; None, false, None
  in
  let _, reversed_sources = List.fold_left (fun (seen, acc) (source : Context.source) ->
    if References.mem source.reference seen then seen, acc
    else References.add source.reference seen, source :: acc)
    (References.empty, []) (events @ chats) in
  let after = execution_basis ~base_path ~keeper_name in
  let unavailable = List.rev !failures in
  let input =
    { Context.sources = List.rev reversed_sources
    ; previous
    ; unavailable
    ; withheld = List.rev !withheld_reasons
    ; execution_basis = (if before = after then after else None)
    }
  in
  { input
  ; pending_queue_empty = events_raw_empty && chats_raw_empty && unavailable = []
  ; stored_version
  ; stored_has_pockets
  }

let capture ~base_path ~keepers_dir ~keeper_name =
  (capture_with_queue_state ~base_path ~keepers_dir ~keeper_name).input
