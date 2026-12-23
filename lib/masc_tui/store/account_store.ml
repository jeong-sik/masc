open Masc_tui_core
open Masc_tui_protocol

type token_source =
  | Token_startup_default
  | Token_runtime_set
  | Token_runtime_cleared

type token_editor = {
  active : bool;
  draft : string;
  error : string option;
}

let empty_token_editor = { active = false; draft = ""; error = None }

type account_row =
  | Own_account of string
  | Operator_account of string

let equal_account_row a b =
  match (a, b) with
  | Own_account x, Own_account y -> String.equal x y
  | Operator_account x, Operator_account y -> String.equal x y
  | Own_account _, Operator_account _ | Operator_account _, Own_account _ ->
      false

type cursor =
  | On_row of account_row
  | Operator_detail of string

type removal_phase =
  | Removal_reading
  | Removal_read of Wire_runtime.account_removal_preview
  | Removal_removing of Wire_runtime.account_removal_preview

type operator_removal = { removal_scope_id : string; removal_phase : removal_phase }

type verification_request = {
  subject : Wire_account.provider_account;
  model : string;
  effort : string option;
  thinking : bool option;
  request_id : int;
}

module Pending = Map.Make (Int)

type verification =
  { latest : int
  ; pending : verification_request Pending.t
  ; displayed : (Wire_account.provider_account * Wire_account.account_verify_response) option
  }

type verification_effect = Present | Refresh | Ignore

let no_verification latest = { latest; pending = Pending.empty; displayed = None }

type t = {
  token_source : token_source;
  token_editor : token_editor;
  clear_token_armed : bool;
  provider_accounts_generation : int;
  provider_accounts : Wire_account.provider_accounts_snapshot Observed.t;
  integrations_generation : int;
  integrations : Wire_account.person_integrations_snapshot Observed.t;
  own_provider_forbidden : string option;
  verification : verification;
  cursor : cursor option;
  scroll_offset : int;
  operator_removal_sequence : int;
  operator_removal : operator_removal option;
}

let empty =
  {
    token_source = Token_startup_default;
    token_editor = empty_token_editor;
    clear_token_armed = false;
    provider_accounts_generation = 0;
    provider_accounts = Observed.unreported;
    integrations_generation = 0;
    integrations = Observed.unreported;
    own_provider_forbidden = None;
    verification = no_verification 0;
    cursor = None;
    scroll_offset = 0;
    operator_removal_sequence = 0;
    operator_removal = None;
  }

let sanitize_token_chunk raw =
  let len = String.length raw in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    let c = raw.[i] in
    let code = Char.code c in
    if code >= 0x20 && code <> 0x7F then Buffer.add_char buf c
  done;
  Buffer.contents buf

let utf8_char_count s =
  let len = String.length s in
  let rec loop i acc =
    if i >= len then acc
    else
      let d = String.get_utf_8_uchar s i in
      let step = Int.max 1 (Uchar.utf_decode_length d) in
      loop (i + step) (acc + 1)
  in
  loop 0 0

let drop_last_utf8 s =
  let len = String.length s in
  if len = 0 then ""
  else
    let rec walk i prev =
      if i >= len then prev
      else
        let d = String.get_utf_8_uchar s i in
        let step = Int.max 1 (Uchar.utf_decode_length d) in
        walk (i + step) i
    in
    let cut = walk 0 0 in
    String.sub s 0 cut

let masked_draft_display (ed : token_editor) =
  let n = utf8_char_count ed.draft in
  if n = 0 then ""
  else
    let dots = Int.min 24 n in
    let buf = Buffer.create ((dots * 3) + 12) in
    for _ = 1 to dots do
      Buffer.add_string buf "•"
    done;
    Buffer.add_string buf (Printf.sprintf " (%d)" n);
    Buffer.contents buf

let open_token_editor t =
  {
    t with
    token_editor = { active = true; draft = ""; error = None };
    clear_token_armed = false;
  }

let close_token_editor t =
  { t with token_editor = empty_token_editor; clear_token_armed = false }

let wipe_token_draft t =
  { t with token_editor = { t.token_editor with draft = ""; error = None } }

let append_token_text raw t =
  let clean = sanitize_token_chunk raw in
  if String.equal clean "" then t
  else
    {
      t with
      token_editor =
        { t.token_editor with draft = t.token_editor.draft ^ clean; error = None };
    }

let backspace_token_text t =
  {
    t with
    token_editor =
      {
        t.token_editor with
        draft = drop_last_utf8 t.token_editor.draft;
        error = None;
      };
  }

let set_token_editor_error msg t =
  { t with token_editor = { t.token_editor with error = Some msg } }

let mark_token_runtime_set t =
  {
    t with
    token_source = Token_runtime_set;
    token_editor = empty_token_editor;
    clear_token_armed = false;
  }

let mark_token_runtime_cleared t =
  {
    t with
    token_source = Token_runtime_cleared;
    token_editor = empty_token_editor;
    clear_token_armed = false;
  }

let mark_token_startup_default t =
  {
    t with
    token_source = Token_startup_default;
    token_editor = empty_token_editor;
    clear_token_armed = false;
  }

let arm_clear_token t = { t with clear_token_armed = true }
let disarm_clear_token t = { t with clear_token_armed = false }

let clamp_idx count idx =
  if count <= 0 then 0 else Int.max 0 (Int.min (count - 1) idx)

let accounts_list t =
  match Observed.to_option t.provider_accounts with
  | Some snap -> snap.provider_accounts
  | None -> []

let integrations_list t =
  match Observed.to_option t.integrations with
  | Some snap -> snap.integrations
  | None -> []

let begin_verification ~provider_account_id ~integration_id ~model ~effort ~thinking t =
  let eligible (account : Wire_account.provider_account) =
    String.equal account.provider_account_id provider_account_id
    && String.equal account.integration_id integration_id
    && Option.is_none account.blocked
  in
  List.find_opt eligible (accounts_list t)
  |> Option.map (fun subject ->
         let request_id = t.verification.latest + 1 in
         let request = { subject; model; effort; thinking; request_id } in
         let pending = Pending.add request_id request t.verification.pending in
         request, { t with verification = { latest = request_id; pending; displayed = None } })

let finish_verification request receipt t =
  let checks = t.verification in
  match Pending.find_opt request.request_id checks.pending with
  | Some current when current = request ->
      let pending = Pending.remove request.request_id checks.pending in
      let displayed, decision =
        if request.request_id = checks.latest then
          Option.map (fun answer -> request.subject, answer) receipt, Present
        else
          let module V = Wire_account.Verification in
          let decision = match receipt with
            | Some { V.outcome = V.Recorded Made; _ } -> Refresh
            | Some { V.outcome = V.Recorded Existing | V.Refused _; _ } | None -> Ignore
          in
          checks.displayed, decision
      in
      { t with verification = { checks with pending; displayed } }, decision
  | Some _ | None -> t, Ignore

let last_verification t =
  Option.map (fun ((subject : Wire_account.provider_account), answer) ->
      subject.provider_account_id, answer) t.verification.displayed

let keep_verification ~keep_pending keep t =
  let checks = t.verification in
  let displayed = match checks.displayed with
    | Some (subject, _) when not (keep subject) -> None
    | value -> value
  in
  let pending =
    if keep_pending then checks.pending
    else Pending.filter (fun _ request -> keep request.subject) checks.pending
  in
  let latest = match Pending.find_opt checks.latest pending with
    | Some request when not (keep request.subject) -> checks.latest + 1
    | Some _ | None -> checks.latest
  in
  { t with verification = { latest; pending; displayed } }

let other_than provider_account_id (subject : Wire_account.provider_account) =
  not (String.equal subject.provider_account_id provider_account_id)

let dismiss_verification ~provider_account_id =
  keep_verification ~keep_pending:true (other_than provider_account_id)

let invalidate_verification ~provider_account_id =
  keep_verification ~keep_pending:false (other_than provider_account_id)

let apply_provider_accounts ~observed_at (snap : Wire_account.provider_accounts_snapshot) t =
  let t =
    { t with
      provider_accounts =
        Observed.settle (Observed.answer ~observed_at snap) t.provider_accounts;
      own_provider_forbidden = None }
  in
  (* A provider id can survive an integration, method or key state change. *)
  keep_verification ~keep_pending:false (fun subject -> List.mem subject (accounts_list t)) t

let apply_integrations ~observed_at (snap : Wire_account.person_integrations_snapshot) t =
  {
    t with
    integrations = Observed.settle (Observed.answer ~observed_at snap) t.integrations;
    own_provider_forbidden = None;
  }

let end_provider_access t =
  { t with
    provider_accounts_generation = t.provider_accounts_generation + 1;
    integrations_generation = t.integrations_generation + 1;
    verification = no_verification t.verification.latest }

let mark_own_provider_forbidden ~at ~reason t =
  let t = end_provider_access t in
  {
    t with
    provider_accounts = Observed.failed ~reason ~retryable:false ~at;
    integrations = Observed.failed ~reason ~retryable:false ~at;
    own_provider_forbidden = Some reason;
  }

let purge_own_provider_data t =
  let t = end_provider_access t in
  {
    t with
    provider_accounts = Observed.unreported;
    integrations = Observed.unreported;
    own_provider_forbidden = None;
    cursor = None;
    scroll_offset = 0;
    operator_removal = None;
  }

let mark_stale t =
  {
    t with
    provider_accounts = Observed.invalidate t.provider_accounts;
    integrations = Observed.invalidate t.integrations;
  }

let row_of_cursor = function
  | On_row row -> row
  | Operator_detail scope_id -> Operator_account scope_id

(* A refresh can drop the stored cursor's row from [rows]. The overlay then
   highlights the first row, so every key handler reads this same cursor
   instead of the stored one. *)
let effective_cursor ~rows t =
  match t.cursor with
  | Some cursor when List.exists (equal_account_row (row_of_cursor cursor)) rows
    ->
      Some cursor
  | Some (On_row _ | Operator_detail _) | None -> (
      match rows with row :: _ -> Some (On_row row) | [] -> None)

let selected_row ~rows t = Option.map row_of_cursor (effective_cursor ~rows t)

let selected_provider_account ~rows t =
  match selected_row ~rows t with
  | Some (Own_account id) ->
      List.find_opt
        (fun (acc : Wire_account.provider_account) ->
          String.equal acc.provider_account_id id)
        (accounts_list t)
  | Some (Operator_account _) | None -> None

let runtimes_for_account ~provider_account_id t =
  match Observed.to_option t.provider_accounts with
  | None -> []
  | Some snap ->
      List.filter
        (fun (rt : Wire_account.provider_runtime) ->
          String.equal rt.provider_account_id provider_account_id)
        snap.runtimes

let all_runtimes t =
  match Observed.to_option t.provider_accounts with
  | None -> []
  | Some snap -> snap.runtimes

(* Two of one model can stand on an account, so an effort or a switch the person
   chose is part of the name. *)
let runtime_name (rt : Wire_account.provider_runtime) =
  match (rt.effort, rt.thinking) with
  | Some effort, _ ->
      let name = rt.model ^ " " ^ effort in
      Say.make ~ko:name ~en:name
  | None, Some true -> Say.make ~ko:(rt.model ^ " 생각 켬") ~en:(rt.model ^ " thinking on")
  | None, Some false -> Say.make ~ko:(rt.model ^ " 생각 끔") ~en:(rt.model ^ " thinking off")
  | None, None -> Say.make ~ko:rt.model ~en:rt.model

let unread_reason = function
  | Wire_account.Unread_configuration_unavailable ->
      Say.make ~ko:"설정을 읽지 못함" ~en:"settings not read"
  | Wire_account.Unread_template_not_declared ->
      Say.make ~ko:"서비스가 빠짐" ~en:"service removed"
  | Wire_account.Unread_not_materialized ->
      Say.make ~ko:"지금 부를 수 없음" ~en:"cannot be called now"

type offer =
  | Offer_unread
  | Offer_no_service
  | Offer of Wire_account.person_model list

let offer_of ~integration_id t =
  match Observed.to_option t.integrations with
  | None -> Offer_unread
  | Some snap -> (
      match
        List.find_opt
          (fun (it : Wire_account.person_integration) ->
            String.equal it.integration_id integration_id)
          snap.integrations
      with
      | None -> Offer_no_service
      | Some { models; _ } -> Offer models)

let index_of_row ~rows row =
  let rec go i = function
    | [] -> None
    | r :: rest -> if equal_account_row r row then Some i else go (i + 1) rest
  in
  go 0 rows

let move_selection ~rows ~delta t =
  let count = List.length rows in
  if count <= 0 then { t with cursor = None; scroll_offset = 0 }
  else
    let current =
      match selected_row ~rows t with
      | Some row -> Option.value (index_of_row ~rows row) ~default:0
      | None -> 0
    in
    match List.nth_opt rows (clamp_idx count (current + delta)) with
    | Some row -> { t with cursor = Some (On_row row); scroll_offset = 0 }
    | None -> { t with cursor = None }

let keep_sent_removal = function
  | Some { removal_phase = Removal_removing _; _ } as pending -> pending
  | Some { removal_phase = (Removal_reading | Removal_read _); _ } | None -> None

let open_operator_detail ~rows t =
  match effective_cursor ~rows t with
  | Some (Operator_detail _) -> Some t
  | Some (On_row (Operator_account scope_id)) ->
      Some
        {
          t with
          cursor = Some (Operator_detail scope_id);
          scroll_offset = 0;
          operator_removal = keep_sent_removal t.operator_removal;
        }
  | Some (On_row (Own_account _)) | None -> None

let close_operator_detail ~rows t =
  match effective_cursor ~rows t with
  | Some (Operator_detail scope_id) ->
      Some
        {
          t with
          cursor = Some (On_row (Operator_account scope_id));
          scroll_offset = 0;
          operator_removal = keep_sent_removal t.operator_removal;
        }
  | Some (On_row _) | None -> None

let operator_detail ~rows t =
  match effective_cursor ~rows t with
  | Some (Operator_detail scope_id) -> Some scope_id
  | Some (On_row _) | None -> None
