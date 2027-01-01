(* See the interface. *)

module Laws = Tool_cable_laws

type cable =
  { patch_id : string
  ; patch_revision : Agent_core_sha256.t Lazy.Mutexed.t
  ; cable_id : string
  ; ends : Patchbay_signal.cable_ends
  }

(* A separate cable or a patch description can change while the judge
   works. The law compares the path and judge, not the evidence version. *)
let equal_cable left right =
  String.equal left.patch_id right.patch_id
  && String.equal left.cable_id right.cable_id
  && Patchbay_signal.equal_cable_ends left.ends right.ends
;;

type judgment = (Patch_walk_laws.block_reason, string, Patchbay_judges.silence) Laws.judgment

type open_question =
  ( Keeper_approval_queue_result.pending_submission
    , Keeper_approval_queue_result.storage_error )
    result

type ended =
  ( Patchbay_passage.not_delivered
    , Patch_walk_laws.block_reason
    , string
    , Patchbay_judges.silence
    , open_question )
    Laws.taken_end

type host =
  { closed :
      base_path:string ->
      keeper_name:string ->
      Patchbay_tool_path.t ->
      Patchbay_passage.not_delivered option
  ; judge :
      base_path:string ->
      keeper_name:string ->
      patch_id:string ->
      judge:Patchbay_judges.judge ->
      call_id:string ->
      tells_place:bool ->
      tells_results:bool ->
      turn:string ->
      call:string ->
      judgment
  ; record :
      base_path:string ->
      keeper_name:string ->
      cable ->
      Patchbay_signal.trigger_envelope ->
      ended ->
      unit
  }

type 'permission answer =
  | Permitted of 'permission
  | Not_taken
  | Patches_unread
  | Waits_unread of open_question
  | Taken of Keeper_gate_types.taken_call * ended

let installed : host option Atomic.t = Atomic.make None

(* The removal takes back its own host only: a later one stays. *)
let install host =
  let mine = Some host in
  Atomic.set installed mine;
  fun () -> ignore (Atomic.compare_and_set installed mine None : bool)
;;

let read (request : Keeper_gate_types.request) =
  let { Keeper_gate_types.base_path; keeper_name; effect_kind; _ } = request in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Patchbay_tool_path.read ~config_root ~keeper_name ~does:effect_kind)
  with
  | Error () -> Laws.Patches_unread
  | Ok None -> Laws.Not_wired
  | Ok (Some ({ Patchbay_tool_path.patch; cable; judge; takes } as found)) ->
    (* As a passage line keeps them, without the judge's name: the judge is
       compared on its own. *)
    let ends =
      let { Patchbay_signal.from_end; to_end } = Patchbay_signal.ends_of_cable cable in
      let port = Patchbay_first_class.port_as_written from_end.port in
      { Patchbay_signal.from_end = { from_end with port }; to_end }
    in
    let wired =
      { Laws.tc_id =
          { patch_id = patch.id
          ; patch_revision = Lazy.Mutexed.from_fun (fun () -> Patchbay_toml.revision patch)
          ; cable_id = cable.id; ends }
      ; tc_judge = judge
      ; tc_takes = takes
      ; tc_closed = None
      }
    in
    (* Whether the cable is open costs a reading of the accounts and of what
       its condition asks about. A call that it is not for needs neither. *)
    (match Atomic.get installed with
     | Some host when Laws.takes ( = ) wired effect_kind ->
       Laws.Wired { wired with tc_closed = host.closed ~base_path ~keeper_name found }
     | Some _ | None -> Laws.Wired wired)
;;

let evidence ~reads_results ~destination (request : Keeper_gate_types.request) =
  let keep_newest = File_setting.(read judge_thinking_blocks) in
  let refused_by_person =
    Keeper_approval_queue.person_refusal
      ~keeper_name:request.keeper_name
      ~tool_name:request.operation
      ~input:request.input
      ~base_path:request.base_path
  in
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let secrets =
      Keeper_secret_redaction.snapshot
        ~base_path:request.base_path
        ~keeper_name:request.keeper_name
    in
    (* The turn holds the input of each call it already made, so it is masked
       as the call is. *)
    let masked value =
      value
      |> Keeper_tool_approval_policy.mask_secret_keys ~scoped_review:false
      |> Keeper_tool_approval_policy.printed_input
           ~redact_text:(Keeper_secret_redaction.redact_approval_text secrets)
    in
    let saved =
      match request.causal_context with
      | None -> `Null
      | Some { Keeper_gate_types.snapshot; _ } -> snapshot ()
    in
    let view = Hitl_summary_request.shown_to_judge ~reads_results ~keep_newest saved in
    let call =
      `Assoc
        ([ "tool", `String request.operation
         ; "effect", `String (Outside_text_vocabulary.effect_name request.effect_kind)
         ; ( "arguments"
           , Keeper_approval_request_fingerprint.canonical_request_json request.input
             |> Keeper_tool_approval_policy.mask_secret_keys
                  ~scoped_review:(Keeper_gate_types.is_scoped_review request.operation) )
         ]
         @ Json_util.string_field_if_present "refused_by_person" refused_by_person
         @ Option.to_list
             (Option.map (fun place -> Keeper_gate_types.destination_key, place) destination))
    in
    masked view.shown, masked call, view.tells_results)
;;

let ask_judge ?destination (request : Keeper_gate_types.request) ~call_id ~patch_id ~judge =
  match Atomic.get installed with
  | None ->
    Log.Keeper.error
      ~keeper_name:request.keeper_name
      "the tool cable of patch %s took a call and no host asks its judge operation=%s"
      patch_id
      request.operation;
    Laws.Said_nothing Patchbay_judges.Nobody_to_ask
  | Some host ->
    (match
       Runtime_tool_withdrawal.wait (fun () ->
         let destination = Option.bind destination (fun look -> look ()) in
         let reads_results = File_setting.(read judge_reads_instructions_and_results) in
         let turn, call, tells_results = evidence ~reads_results ~destination request in
         host.judge
           ~base_path:request.base_path
           ~keeper_name:request.keeper_name
           ~patch_id
           ~judge
           ~call_id
           ~tells_place:(Option.is_some destination)
           ~tells_results
           ~turn
           ~call)
     with
     | Some judgment -> judgment
     | None -> Laws.Said_nothing Patchbay_judges.Call_withdrawn)
;;

(* The patches are read again after the wait for the judge, and the client can
   take its call back meanwhile. *)
let unless_withdrawn (ended : ended) : ended =
  match ended with
  | Laws.Asks_person _ | Laws.Waits_already _ | Laws.Call_stops _ -> ended
  | Laws.Runs_judged ->
    (match Runtime_tool_withdrawal.start (fun () -> ended) with
     | Some ended -> ended
     | None -> Laws.Call_stops (Laws.Stop_unjudged Patchbay_judges.Call_withdrawn))
;;

let decide ?destination ~permitted ~waiting (request : Keeper_gate_types.request) =
  let call_id = "call_" ^ Random_id.uuid_v7 () in
  match
    Laws.decide
      equal_cable
      Patchbay_judges.equal_judge
      ( = )
      (fun () -> read request)
      permitted
      waiting
      request.effect_kind
      (fun { Laws.tc_id = { patch_id; _ }; tc_judge = judge; _ } ->
         ask_judge ?destination request ~call_id ~patch_id ~judge)
      (fun () -> read request)
      (* The same call can be made twice at once and be judged twice. The other
         judgment may have left it to a person by now. *)
      waiting
  with
  | Laws.Runs_permitted permission -> Permitted permission
  | Laws.Gate_answers -> Not_taken
  | Laws.Asks_for_unread_patches -> Patches_unread
  | Laws.Waits_unread question -> Waits_unread question
  | Laws.Cable_answers
      ({ Laws.tc_id = { patch_id; cable_id; _ } as cable; tc_judge; _ }, ended) ->
    let ended = unless_withdrawn ended in
    Option.iter
      (fun host ->
         host.record
           ~base_path:request.base_path
           ~keeper_name:request.keeper_name
           cable
           (Patchbay_tool_path.event
              ~keeper_name:request.keeper_name
              ~call_id
              ~tool_name:request.operation
              ~does:request.effect_kind)
           ended)
      (Atomic.get installed);
    let judge_id = Patchbay_first_class.slug_to_string tc_judge.id in
    Taken ({ patch_id; cable_id; judge_id; call_id }, ended)
;;
