open Result.Syntax
module Host = Keeper_official_client_host
module Runtime_acp_protocol = Runtime_acp_protocol
module Runtime_acp_client = Runtime_acp_client
module Outbox = Keeper_client_tool_outbox
module Fit = Keeper_acp_start_fit
module Session_store = Keeper_official_client_session_store

type results =
  { snapshot : Outbox.snapshot
  ; start_carrier : Outbox.carrier
  ; resume_carrier : Outbox.carrier
  ; record_delivery : Host.transmitted_model_input -> unit
  }

(* A failed write leaves the results inline. The history fit and final
   typed refusal remain authoritative. *)
let switch ~keeper_name carrier =
  match Outbox.switch_to_address carrier with
  | Ok Keeper_memory_delivery_reprojection.Reprojected -> true
  | Ok Keeper_memory_delivery_reprojection.Unchanged -> false
  | Error detail ->
    Log.Keeper.warn ~keeper_name
      "ACP retained results stay inline after address preparation failed: %s" detail;
    false
;;

let results_for_run ~base_path ~keeper_name ~viewer ~read_media =
  (* Serial attempts share the first successful read. A new receipt stays
     outside the snapshot that the eventual acceptance will acknowledge. *)
  let loaded = ref None in
  let last_delivery = ref None in
  let load () =
    match !loaded with
    | Some results -> Ok results
    | None ->
      let* snapshot = Outbox.load ~base_path ~keeper_name ~viewer in
      let project = Outbox.prepare_carriers ~base_path ~read_media snapshot in
      loaded := Some (snapshot, project);
      Ok (snapshot, project)
  in
  fun (prepared : Host.prepared_turn) ->
    let* snapshot, project = load () in
    let artifact_reader_available =
      Outbox.receipt_ids snapshot <> []
      && Result.is_ok (Keeper_recovery_transmission.require_reader prepared.tools)
    in
    let start_carrier =
      match !last_delivery with
      | Some (reader, prior) when Bool.equal reader artifact_reader_available -> prior
      | None -> project ~artifact_reader_available
      | Some (_, prior) ->
        (* Do this before a capacity retry reserves space for its results.
           The inline form may exceed the new capacity on its own. *)
        let current = project ~artifact_reader_available in
        (match Outbox.carrier_form prior with
         | Inline -> ()
         | By_address -> ignore (switch ~keeper_name current));
        current
    in
    let resume_carrier = project ~artifact_reader_available in
    let record_delivery transmitted =
      let carrier =
        match transmitted with
        | Host.Held_by_client_session -> resume_carrier
        | Host.Whole_input_transmitted _ -> start_carrier
      in
      last_delivery := Some (artifact_reader_available, carrier)
    in
    Ok { snapshot; start_carrier; resume_carrier; record_delivery }
;;

type start =
  { prompt : string
  ; system_prompt_append : string option
  ; messages : Agent_core.Types.message list
  }

(* The prompt has one text block. Images have their own validation. *)
let prompt_bytes prompt = Runtime_acp_client.prompt_text_bytes [ Runtime_acp_protocol.Text_block prompt ]

let with_results carrier (prepared : Host.prepared_turn) =
  match Outbox.carrier_message carrier with
  | None -> prepared
  | Some message -> { prepared with messages = prepared.messages @ [ message ] }
;;

let start ?(reduce_previous = fun () -> false) ~keeper_name ~driver ~carrier ~use_meta_append ~started_at ~goal ~project_within
    (prepared : Host.prepared_turn) =
  let render history =
    let turn = with_results carrier { prepared with messages = history } in
    let messages = turn.messages in
    if use_meta_append
    then (
      let history =
        List.map
          (fun message ->
             Host.history_role_label message.Agent_core.Types.role
             ^ Host.encode_start_message ~started_at message)
          messages
      in
      let body = String.concat "\n\n" (history @ [ goal ]) in
      Ok
        { prompt = Host.start_prompt turn body
        ; system_prompt_append = Some turn.system_prompt
        ; messages
        })
    else (
      let* prompt =
        Host.framed_prompt_for_turn
          ?composed_context:turn.composed_context
          ~held:[]
          ~delivery:(Host.Framed_start { started_at })
          ~goal
          turn
      in
      Ok { prompt; system_prompt_append = None; messages })
  in
  let* whole =
    render prepared.messages |> Result.map_error (fun error -> Fit.Failed error)
  in
  match Runtime_acp_protocol.check_message_bytes driver ~message_bytes:(prompt_bytes whole.prompt) with
  | Ok () -> Ok whole
  | Error { max_bytes; _ } ->
    let measured history start =
      let history_bytes =
        List.fold_left (fun n message -> n + Host.measure_message_bytes message) 0 history
      in
      start, { Fit.message_bytes = prompt_bytes start.prompt; history_bytes }
    in
    let compose_whole () =
      (* Try the same history first. A refused write must not be attempted
         again for every budget in the search. *)
      let* start = if switch ~keeper_name carrier then render prepared.messages else Ok whole in
      Ok (measured prepared.messages start)
    in
    let compose_within ~history_budget =
      let* history = project_within ~history_budget in
      let* start = render history |> Result.map_error (fun error -> Fit.Compose_failed error) in
      Ok (measured history start)
    in
    let* whole, size = compose_whole () |> Result.map_error (fun e -> Fit.Failed e) in
    if size.message_bytes > max_bytes && reduce_previous () then
      Error (Fit.Over {message_bytes=size.message_bytes; max_bytes})
    else
      Fit.fit ~max_bytes ~compose_whole:(fun () -> Ok (whole, size)) ~compose_within
;;

let resume ~keeper_name ~driver ~carrier ~held ~system_notice ~goal prepared =
  let render () =
    let turn = with_results carrier prepared in
    let delivery =
      Host.resume_prompt ~goal ~held ~turn_observation:turn.turn_observation
        ?composed_context:turn.composed_context turn.messages
    in
    match system_notice with
    | None -> delivery
    | Some notice -> { delivery with prompt = notice ^ "\n\n" ^ delivery.prompt }
  in
  let whole = render () in
  (* A digest already held by this session contributed no receipt bytes to
     the delta. Replacing it would add a result to an unrelated overrun. *)
  let carried () =
    List.exists
      (fun (entry : Session_store.held_context) ->
         entry.context = Session_store.Tool_result_receipts && not (List.mem entry held))
      whole.held_context
  in
  match Runtime_acp_protocol.check_message_bytes driver ~message_bytes:(prompt_bytes whole.prompt) with
  | Ok () -> whole
  | Error _ -> if carried () && switch ~keeper_name carrier then render () else whole
;;
