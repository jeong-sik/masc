open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_ui

type delegate_kind =
  | Delegate_invoke
  | Delegate_status
  | Delegate_cancel

type delegate_summary = {
  kind : delegate_kind;
  target_keeper : string option;
  target_keepers : string list;
  operation_count : int;
  prompt_preview : string option;
  operation_id : string option;
  artifact_count : int;
}

let sanitize_delegate_field (raw : string) : string option =
  let pass1 = Chat_secrets.scrub_secrets_in_text raw in
  let flat =
    String.trim (String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c) pass1)
  in
  if String.equal flat "" then None
  else
    let pass2 = Chat_secrets.scrub_secrets_in_text flat in
    let clean =
      if Json_tree.is_secret_value pass2 then "[redacted]" else pass2
    in
    if String.equal (String.trim clean) "" then None else Some clean

let strip_leading_at s =
  let len = String.length s in
  let rec loop i =
    if i < len && Char.equal s.[i] '@' then loop (i + 1) else i
  in
  let start = loop 0 in
  if start = 0 then s else String.sub s start (len - start)

let sanitize_delegate_target (raw : string) : string option =
  match sanitize_delegate_field raw with
  | None -> None
  | Some clean ->
      let stripped = strip_leading_at clean in
      if String.equal stripped "" then None else Some stripped

let extract_delegate_summary ~tool_name ~raw_json : delegate_summary option =
  let kind_opt =
    match Keeper_tool_name.of_string (String.trim tool_name) with
    | Some Keeper_delegate -> Some Delegate_invoke
    | Some (Keeper_delegate_status | Keeper_delegate_status_many) ->
        Some Delegate_status
    | Some Keeper_delegate_cancel -> Some Delegate_cancel
    | Some
        ( Keeper_audit | Keeper_clear | Keeper_delegate_targets | Keeper_down
        | Keeper_list | Keeper_msg | Keeper_reset | Keeper_runtime_assign
        | Keeper_sandbox_start | Keeper_sandbox_stop | Keeper_status | Keeper_up )
    | None ->
        None
  in
  match kind_opt with
  | None -> None
  | Some kind ->
      let str_field kvs key =
        match List.assoc_opt key kvs with
        | Some (`String s) -> sanitize_delegate_field s
        | Some _ | None -> None
      in
      let target_of_kvs kvs =
        let raw_target =
          match List.assoc_opt "target" kvs with
          | Some (`Assoc tfields) -> (
              match List.assoc_opt "name" tfields with
              | Some (`String s) -> Some s
              | Some _ | None -> None)
          | Some (`String s) -> Some s
          | Some _ | None -> (
              match List.assoc_opt "keeper_name" kvs with
              | Some (`String s) -> Some s
              | Some _ | None -> (
                  match List.assoc_opt "delegate" kvs with
                  | Some (`String s) -> Some s
                  | Some _ | None -> None))
        in
        Option.bind raw_target sanitize_delegate_target
      in
      let target_keeper, target_keepers, operation_count, prompt_preview, operation_id, artifact_count =
        match Yojson.Safe.from_string (String.trim raw_json) with
        | json -> (
            match Chat_secrets.scrub_json_secrets json with
            | `Assoc kvs ->
                let rev_targets = ref [] in
                let add_target t =
                  if not (List.exists (String.equal t) !rev_targets) then
                    rev_targets := t :: !rev_targets
                in
                Option.iter add_target (target_of_kvs kvs);
                let first_batch_op = ref None in
                let batch_count =
                  match List.assoc_opt "operations" kvs with
                  | Some (`List ops) ->
                      List.iter
                        (function
                          | `Assoc op_kvs ->
                              Option.iter add_target (target_of_kvs op_kvs);
                              if Option.is_none !first_batch_op then
                                first_batch_op :=
                                  (match str_field op_kvs "operation_id" with
                                  | Some _ as o -> o
                                  | None -> str_field op_kvs "request_id")
                          | _ -> ())
                        ops;
                      List.length ops
                  | Some _ | None -> 0
                in
                let targets = List.rev !rev_targets in
                let primary_target = List.nth_opt targets 0 in
                let prompt =
                  match str_field kvs "prompt" with
                  | Some _ as p -> p
                  | None -> str_field kvs "message"
                in
                let op_id =
                  match str_field kvs "operation_id" with
                  | Some _ as o -> o
                  | None -> (
                      match str_field kvs "request_id" with
                      | Some _ as r -> r
                      | None -> !first_batch_op)
                in
                let op_count =
                  if batch_count > 0 then batch_count
                  else if Option.is_some op_id then 1
                  else 0
                in
                let artifacts =
                  match List.assoc_opt "artifacts" kvs with
                  | Some (`List xs) -> List.length xs
                  | Some _ | None -> 0
                in
                (primary_target, targets, op_count, prompt, op_id, artifacts)
            | _ -> (None, [], 0, None, None, 0))
        | exception Yojson.Json_error _ -> (None, [], 0, None, None, 0)
      in
      Some
        {
          kind;
          target_keeper;
          target_keepers;
          operation_count;
          prompt_preview;
          operation_id;
          artifact_count;
        }

let format_short_tool_label ~(lang : Say.lang) ~tool_name ~raw_json =
  match extract_delegate_summary ~tool_name ~raw_json with
  | None -> tool_name
  | Some del -> (
      let base =
        match del.kind, lang with
        | Delegate_invoke, Say.Lang_ko -> "위임"
        | Delegate_invoke, Say.Lang_en -> "Delegate"
        | Delegate_status, Say.Lang_ko -> "위임조회"
        | Delegate_status, Say.Lang_en -> "Delegate status"
        | Delegate_cancel, Say.Lang_ko -> "위임취소"
        | Delegate_cancel, Say.Lang_en -> "Delegate cancel"
      in
      match del.target_keepers with
      | [] ->
          if del.operation_count > 1 then
            match lang with
            | Say.Lang_ko -> Printf.sprintf "%s(%d건)" base del.operation_count
            | Say.Lang_en -> Printf.sprintf "%s(%d)" base del.operation_count
          else base
      | [ single ] -> Printf.sprintf "%s(@%s)" base single
      | t1 :: t2 :: rest ->
          let shown = Printf.sprintf "@%s,@%s" t1 t2 in
          let n_rest = List.length rest in
          if n_rest > 0 then
            match lang with
            | Say.Lang_ko -> Printf.sprintf "%s(%s 외 %d)" base shown n_rest
            | Say.Lang_en -> Printf.sprintf "%s(%s +%d)" base shown n_rest
          else Printf.sprintf "%s(%s)" base shown)

let summarize_tool_histogram ~(lang : Say.lang) ?(max_unique = 4) items =
  let counts : (string * int) list ref = ref [] in
  List.iter
    (fun (tool_name, raw_json) ->
      let lbl = format_short_tool_label ~lang ~tool_name ~raw_json in
      let rec bump = function
        | [] -> [ (lbl, 1) ]
        | (k, n) :: rest when String.equal k lbl -> (k, n + 1) :: rest
        | pair :: rest -> pair :: bump rest
      in
      counts := bump !counts)
    items;
  let all = !counts in
  let shown =
    all
    |> List.take (Int.max 1 max_unique)
    |> List.map (fun (lbl, n) ->
           if n > 1 then Printf.sprintf "%s ×%d" lbl n else lbl)
  in
  let rest = List.length all - List.length shown in
  let parts =
    if rest > 0 then
      let more =
        match lang with
        | Say.Lang_ko -> Printf.sprintf "외 %d종" rest
        | Say.Lang_en -> Printf.sprintf "+%d more" rest
      in
      shown @ [ more ]
    else shown
  in
  String.concat Typography.sep_dot parts

let count_history_thinking_rows ~theme ~(mode : Fleet_state.thinking_display) ~width =
  function
  | None -> 0
  | Some thinking -> (
      match mode with
      | Fleet_state.Thinking_hidden -> 0
      | Fleet_state.Thinking_folded -> (
          match thinking with
          | Wire_chat_history.Thinking_redacted | Wire_chat_history.Thinking_partial _ -> 1
          | Wire_chat_history.Thinking_visible text ->
              if String.equal (String.trim text) "" then 0 else 1)
      | Fleet_state.Thinking_full -> (
          match thinking with
          | Wire_chat_history.Thinking_redacted -> 1
          | Wire_chat_history.Thinking_visible text ->
              if String.equal (String.trim text) "" then 0
              else
                1
                + List.length
                    (Chat_tool_output.thinking_body_lines ~theme ~width text)
          | Wire_chat_history.Thinking_partial text ->
              if String.equal (String.trim text) "" then 1
              else
                1
                + List.length
                    (Chat_tool_output.thinking_body_lines ~theme ~width text)))

type 'a tool_group = Single of 'a | Grouped of 'a * 'a list

let tools_mode (model : Model.t) = model.fleet.chat_tools_mode

type tool_detail_section =
  | Tool_section_label of { text : Say.t; tone : Theme.status_token option }
  | Tool_section_payload of { raw : string; tools_mode : Slash.tools_mode }
  | Tool_section_notice of { text : Say.t; tone : Theme.status_token option }

let nonblank_opt s =
  if String.equal (String.trim s) "" then None else Some s

let nonblank_opt_opt = function
  | Some s -> nonblank_opt s
  | None -> None

let format_bytes_short n =
  if n < 1024 then Printf.sprintf "%dB" n
  else if n < 1024 * 1024 then
    Printf.sprintf "%.1fKB" (float_of_int n /. 1024.0)
  else Printf.sprintf "%.1fMB" (float_of_int n /. (1024.0 *. 1024.0))

let project_tool_details ~(tools_mode : Slash.tools_mode) ~args ~inline_result
    ~execution_id ~tool_running ~(keeper_state : Keeper_context_store.keeper_state)
    : tool_detail_section list =
  match tools_mode with
  | Slash.Tools_compact -> []
  | Slash.Tools_results | Slash.Tools_full ->
      let args_opt = nonblank_opt_opt args in
      let inline_opt = nonblank_opt_opt inline_result in
      let payload_or_empty content =
        match nonblank_opt content with
        | Some s -> [ Tool_section_payload { raw = s; tools_mode } ]
        | None ->
            [
              Tool_section_notice
                {
                  text = Say.make ~ko:"(빈 결과)" ~en:"(empty result)";
                  tone = None;
                };
            ]
      in
      let result_is_error, result_sections =
        match execution_id with
        | Some eid -> (
            let inflight =
              Keeper_context_store.is_tool_result_inflight ~execution_id:eid
                keeper_state
            in
            let page_err =
              Keeper_context_store.tool_result_page_error ~execution_id:eid
                keeper_state
            in
            let obs =
              Keeper_context_store.tool_result_for_execution ~execution_id:eid
                keeper_state
            in
            match obs with
            | Observed.Value
                { data = Wire_keeper_tool_calls.Tool_result_page p; _ } ->
                let loaded =
                  Int.max (String.length p.content) p.next_offset
                in
                let total = Int.max loaded p.total_bytes in
                let is_bin = Keeper_context_store.is_binary_encoding p.encoding in
                let progress_notice =
                  if inflight then
                    [
                      Tool_section_notice
                        {
                          text =
                            Say.make
                              ~ko:
                                (Printf.sprintf
                                   "%s / %s · 다음 페이지 불러오는 중…"
                                   (format_bytes_short loaded)
                                   (format_bytes_short total))
                              ~en:
                                (Printf.sprintf
                                   "%s / %s · Loading next page…"
                                   (format_bytes_short loaded)
                                   (format_bytes_short total));
                          tone = Some Theme.Status_active;
                        };
                    ]
                  else
                    match page_err with
                    | Some
                        (Keeper_context_store.Page_continuation_failed
                           { reason; retryable }) ->
                        let clean = Chat_secrets.scrub_secrets_in_text reason in
                        let detail =
                          if String.equal (String.trim clean) "" then ""
                          else " · " ^ clean
                        in
                        let retry_ko, retry_en =
                          if retryable then
                            match tools_mode with
                            | Slash.Tools_results ->
                                ( " · [Ctrl+O] 재시도 · Tool Calls [Enter]"
                                , " · [Ctrl+O] retry · Tool Calls [Enter]" )
                            | Slash.Tools_full | Slash.Tools_compact ->
                                ( " · Tool Calls [Enter] 재시도"
                                , " · Tool Calls [Enter] retry" )
                          else
                            ( " · Tool Calls [Enter] 재시도"
                            , " · Tool Calls [Enter] retry" )
                        in
                        [
                          Tool_section_notice
                            {
                              text =
                                Say.make
                                  ~ko:
                                    (Printf.sprintf
                                       "%s / %s · 다음 페이지 실패%s%s"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total) retry_ko
                                       detail)
                                  ~en:
                                    (Printf.sprintf
                                       "%s / %s · Next page failed%s%s"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total) retry_en
                                       detail);
                              tone = Some Theme.Status_attention;
                            };
                        ]
                    | Some (Keeper_context_store.Page_source_changed reason) ->
                        let clean = Chat_secrets.scrub_secrets_in_text reason in
                        let detail =
                          if String.equal (String.trim clean) "" then ""
                          else " · " ^ clean
                        in
                        [
                          Tool_section_notice
                            {
                              text =
                                Say.make
                                  ~ko:
                                    (Printf.sprintf
                                       "%s / %s · 원본 결과 변경됨 · Tool Calls [Enter] 처음부터 다시 불러오기%s"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total) detail)
                                  ~en:
                                    (Printf.sprintf
                                       "%s / %s · Source changed · Tool Calls [Enter] reload from start%s"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total) detail);
                              tone = Some Theme.Status_attention;
                            };
                        ]
                    | None when is_bin && not p.eof ->
                        [
                          Tool_section_notice
                            {
                              text =
                                Say.make
                                  ~ko:
                                    (Printf.sprintf
                                       "%s / %s · 일부 표시 · 바이너리(base64) 구간"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total))
                                  ~en:
                                    (Printf.sprintf
                                       "%s / %s · Partial · binary (base64) slice"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total));
                              tone = None;
                            };
                        ]
                    | None when is_bin ->
                        [
                          Tool_section_notice
                            {
                              text =
                                Say.make
                                  ~ko:
                                    (Printf.sprintf
                                       "%s · 바이너리(base64) · 전체"
                                       (format_bytes_short total))
                                  ~en:
                                    (Printf.sprintf
                                       "%s · Binary (base64) · full"
                                       (format_bytes_short total));
                              tone = None;
                            };
                        ]
                    | None when not p.eof ->
                        let hint_ko, hint_en =
                          match tools_mode with
                          | Slash.Tools_results ->
                              ( "[Ctrl+O] 더보기 · Tool Calls [Enter] 이어보기"
                              , "[Ctrl+O] more · Tool Calls [Enter] load more" )
                          | Slash.Tools_full | Slash.Tools_compact ->
                              ( "Tool Calls [Enter] 이어보기"
                              , "Tool Calls [Enter] load more" )
                        in
                        [
                          Tool_section_notice
                            {
                              text =
                                Say.make
                                  ~ko:
                                    (Printf.sprintf "%s / %s · %s"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total) hint_ko)
                                  ~en:
                                    (Printf.sprintf "%s / %s · %s"
                                       (format_bytes_short loaded)
                                       (format_bytes_short total) hint_en);
                              tone = None;
                            };
                        ]
                    | None -> []
                in
                (p.is_error, payload_or_empty p.content @ progress_notice)
            | Observed.Value
                { data = Wire_keeper_tool_calls.Tool_result_pending; _ } -> (
                match inline_opt with
                | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
                | None ->
                    if inflight then
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 불러오는 중…"
                                  ~en:"Loading result…";
                              tone = Some Theme.Status_active;
                            };
                        ] )
                    else
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 기록 대기 중"
                                  ~en:"Result pending";
                              tone = Some Theme.Status_active;
                            };
                        ] ))
            | Observed.Value
                { data = Wire_keeper_tool_calls.Tool_result_unavailable reason; _ } -> (
                match inline_opt with
                | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
                | None ->
                    if inflight then
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 불러오는 중…"
                                  ~en:"Loading result…";
                              tone = Some Theme.Status_active;
                            };
                        ] )
                    else
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Wire_keeper_tool_calls.tool_result_unavailable_say
                                  reason;
                              tone = None;
                            };
                        ] ))
            | Observed.Absent -> (
                match inline_opt with
                | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
                | None ->
                    if inflight then
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 불러오는 중…"
                                  ~en:"Loading result…";
                              tone = Some Theme.Status_active;
                            };
                        ] )
                    else
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"저장된 결과 없음"
                                  ~en:"No stored result";
                              tone = None;
                            };
                        ] ))
            | Observed.Failed { reason; _ } -> (
                match inline_opt with
                | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
                | None ->
                    if inflight then
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 불러오는 중…"
                                  ~en:"Loading result…";
                              tone = Some Theme.Status_active;
                            };
                        ] )
                    else
                      let clean = Chat_secrets.scrub_secrets_in_text reason in
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make
                                  ~ko:("결과 조회 실패: " ^ clean)
                                  ~en:("Result fetch failed: " ^ clean);
                              tone = Some Theme.Status_attention;
                            };
                        ] ))
            | Observed.Loading _ -> (
                match inline_opt with
                | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
                | None ->
                    ( false
                    , [
                        Tool_section_notice
                          {
                            text =
                              Say.make ~ko:"결과 불러오는 중…"
                                ~en:"Loading result…";
                            tone = Some Theme.Status_active;
                          };
                      ] ))
            | Observed.Unreported -> (
                match inline_opt with
                | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
                | None ->
                    if inflight then
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 불러오는 중…"
                                  ~en:"Loading result…";
                              tone = Some Theme.Status_active;
                            };
                        ] )
                    else if tool_running then
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"실행 중 · 결과 대기"
                                  ~en:"Running · awaiting result";
                              tone = Some Theme.Status_active;
                            };
                        ] )
                    else
                      ( false
                      , [
                          Tool_section_notice
                            {
                              text =
                                Say.make ~ko:"결과 미로드 · [Ctrl+O] 조회"
                                  ~en:"Result not loaded · [Ctrl+O] fetch";
                              tone = None;
                            };
                        ] )))
        | None -> (
            match inline_opt with
            | Some r -> (false, [ Tool_section_payload { raw = r; tools_mode } ])
            | None ->
                if tool_running then
                  ( false
                  , [
                      Tool_section_notice
                        {
                          text =
                            Say.make ~ko:"실행 중 · 결과 대기"
                              ~en:"Running · awaiting result";
                          tone = Some Theme.Status_active;
                        };
                    ] )
                else (false, []))
      in
      let result_label =
        if result_is_error then
          Tool_section_label
            {
              text = Say.make ~ko:"결과 (오류)" ~en:"Result (error)";
              tone = Some Theme.Status_critical;
            }
        else
          Tool_section_label
            { text = Say.make ~ko:"결과" ~en:"Result"; tone = None }
      in
      match (args_opt, result_sections) with
      | Some a, [] -> [ Tool_section_payload { raw = a; tools_mode } ]
      | Some a, _ :: _ ->
          [
            Tool_section_label
              { text = Say.make ~ko:"입력" ~en:"Args"; tone = None };
            Tool_section_payload { raw = a; tools_mode };
            result_label;
          ]
          @ result_sections
      | None, _ :: _ -> result_label :: result_sections
      | None, [] -> []

let count_tool_detail_rows ~theme ~width sections =
  List.fold_left
    (fun acc -> function
      | Tool_section_label _ | Tool_section_notice _ -> acc + 1
      | Tool_section_payload { raw; tools_mode } ->
          let shown, hidden =
            Chat_tool_output.tool_output_display_lines ~theme ~tools_mode ~width raw
          in
          acc + List.length shown + if hidden > 0 then 1 else 0)
    0 sections

let consecutive_tool_groups ~tools_mode ~same rows =
  match tools_mode with
  | Slash.Tools_results | Slash.Tools_full -> List.map (fun row -> Single row) rows
  | Slash.Tools_compact ->
      let rec take first taken = function
        | row :: rest when same first row -> take first (row :: taken) rest
        | rest -> (List.rev taken, rest)
      in
      let rec loop groups = function
        | [] -> List.rev groups
        | row :: rest ->
            let related, remaining = take row [] rest in
            let item =
              match related with
              | [] -> Single row
              | _ :: _ -> Grouped (row, related)
            in
            loop (item :: groups) remaining
      in
      loop [] rows

let history_tool_groups ~tools_mode rows =
  let can_group (row : Wire_chat_history.chat_message) =
    match row.role with
    | Wire_chat_history.Role_tool -> Option.is_none row.failure_kind
    | Wire_chat_history.Role_user | Wire_chat_history.Role_peer _ | Wire_chat_history.Role_assistant
    | Wire_chat_history.Role_system | Wire_chat_history.Role_approval _
    | Wire_chat_history.Role_request_failure -> false
  in
  let turn_ref (row : Wire_chat_history.chat_message) =
    match row.turn_ref, row.provenance with
    | Some id, _ -> Some id
    | None, Some { delivery_key = Autonomous_turn id; _ } ->
        Some (Ids.Turn_ref.to_string id)
    | None, (None | Some {
        delivery_key =
          ( Operation _ | Operation_checkpoint _ | Operation_native _
          | Workspace_message _ | Connector_message _ | Approval_lifecycle _
          | Operator_reply _ );
        _;
      }) -> None
  in
  let same a b =
    can_group a && can_group b
    &&
    match turn_ref a, turn_ref b with
    | Some a, Some b -> String.equal a b
    | (Some _ | None), (Some _ | None) -> false
  in
  consecutive_tool_groups ~tools_mode ~same rows

let stream_tool_groups ~tools_mode rows =
  let succeeded (call : Fleet_state.active_tool_call) =
    match call.tool_state with
    | Fleet_state.Tool_settled -> Option.equal Bool.equal call.ok (Some true)
    | Fleet_state.Tool_pending | Fleet_state.Tool_unfinished
    | Fleet_state.Tool_result_pending _ -> false
  in
  let same a b =
    succeeded a && succeeded b && Option.equal Int.equal a.stream_scope b.stream_scope
  in
  consecutive_tool_groups ~tools_mode ~same rows

(* RFC open-tool-carries-cohort-and-reach D4. Open work in the order the
   server lists it; calls that run at once are gathered under one piece. Row counting and drawing both read these pieces. *)
type progress_piece =
  | Progress_single of Wire_keeper_turns.turn_open_activity
  | Progress_batch of { size : int; members : Wire_keeper_turns.turn_open_activity list }

type progress_group =
  | Planned of int
  | Unplanned
    (* Claude Code and Codex send their calls one by one, so the host plans no
       batch for them and each says it is a batch of one. The ones that run now
       run together. *)

let concurrent_batch_of = function
  | Wire_keeper_turns.Open_tool { cohort = Some { Wire_keeper_turns.concurrent = true; batch_size; batch_index }; _ }
    when batch_size > 1 ->
      Some (Planned batch_index, batch_size)
  | Wire_keeper_turns.Open_tool
      { cohort = Some { Wire_keeper_turns.concurrent = true; _ }; stage = Wire_keeper_turns.Tool_executing; _ } ->
      Some (Unplanned, 1)
  | Wire_keeper_turns.Open_tool
      { cohort = Some { Wire_keeper_turns.concurrent = true; _ }; stage = Wire_keeper_turns.Tool_requested; _ }
  | Wire_keeper_turns.Open_tool { cohort = Some { Wire_keeper_turns.concurrent = false; _ }; _ }
  | Wire_keeper_turns.Open_tool { cohort = None; _ }
  | Wire_keeper_turns.Open_response _ ->
      None

let same_group left right =
  match left, right with
  | Planned left, Planned right -> Int.equal left right
  | Unplanned, Unplanned -> true
  | Planned _, Unplanned | Unplanned, Planned _ -> false

let progress_pieces activities =
  let rec go acc = function
    | [] -> List.rev acc
    | activity :: rest -> (
        match concurrent_batch_of activity with
        | None -> go (Progress_single activity :: acc) rest
        | Some (group, size) -> (
            let members, rest =
              List.partition
                (fun other ->
                  match concurrent_batch_of other with
                  | Some (other_group, _) -> same_group group other_group
                  | None -> false)
                rest
            in
            match group, members with
            | Unplanned, [] -> go (Progress_single activity :: acc) rest
            | Planned _, _ | Unplanned, _ :: _ ->
                let size = max size (1 + List.length members) in
                go (Progress_batch { size; members = activity :: members } :: acc) rest))
  in
  go [] activities

let progress_row_count (turn : Wire_keeper_turns.active_turn) =
  match turn.preview with
  | Some { Wire_keeper_turns.open_activities = Some (_ :: _ as activities); _ } ->
      List.fold_left
        (fun n -> function
          | Progress_single _ -> n + 1
          | Progress_batch { members; _ } -> n + 1 + List.length members)
        0 (progress_pieces activities)
  | Some { Wire_keeper_turns.open_activities = Some [] | None; _ } | None -> 0
