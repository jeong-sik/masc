module Ask = Keeper_ask
module Choice = Keeper_microvm_volume_choice
module Copying = Keeper_microvm_volume_copying
module Names = Keeper_sandbox_microvm_work_volume
module Other = Keeper_microvm_volume_other_choice
module Probe = Keeper_sandbox_microvm_volume_probe
module Record = Keeper_microvm_volume_record
module Store = Keeper_ask_store
module String_set = Set.Make (String)

let applies_to ~(profile : Keeper_types_profile_sandbox.sandbox_profile)
    ~(backend : Keeper_microvm_backend.t option) =
  match profile with
  | Micro_vm -> backend = Some Keeper_microvm_backend.Apple_container
  | Docker | Remote_ssh -> false
;;

type t =
  { run : Copying.run
  ; run_helper : string list -> Unix.process_status * string * string
  ; available_bytes : string -> (int, string) result
  ; in_background : (unit -> unit) -> (unit, string) result
  ; timeout_sec : float
  ; base_path : string
  ; keeper_name : string
  ; created_at : string
  ; image : string
  }

let in_background job =
  Eio_context.run_on_owner_domain (fun () ->
    match Eio_context.get_owner_root_switch_opt () with
    | Some sw ->
      Eio.Fiber.fork ~sw (fun () -> Eio_context.with_turn_switch sw job);
      Ok ()
    | None -> Error "this process has nothing that outlives the turn")
;;

(* ── Copies that run now ───────────────────────────────────────── *)

let running : String_set.t Atomic.t = Atomic.make String_set.empty

let key ~base_path ~keeper_name = Record.path ~base_path ~keeper_name
let is_running key = String_set.mem key (Atomic.get running)

let rec claim key =
  let current = Atomic.get running in
  (not (String_set.mem key current))
  && (Atomic.compare_and_set running current (String_set.add key current) || claim key)
;;

let rec release key =
  let current = Atomic.get running in
  if not (Atomic.compare_and_set running current (String_set.remove key current))
  then release key
;;

let copy_is_running =
  "microvm_volume_copying: this Keeper's work volume is being copied; its guest starts after that"
;;

(* ── What the question says ────────────────────────────────────── *)

let volume_question_id = "volume"
let unfinished_question_id = "unfinished_copy"
let delete_choice_id = "delete"
let gibibytes bytes = Printf.sprintf "%.1f GiB" (float_of_int bytes /. 1073741824.)

let prompt question =
  let must_choose = "\n\n이 Keeper가 쓸 파일을 골라야 샌드박스가 켜집니다." in
  match question with
  | Choice.Shared { volume; others } ->
    Printf.sprintf "볼륨 %s에 다른 작업 공간이 적혀 있습니다.\n%s%s" volume
      (String.concat "\n" (List.map (fun path -> "- " ^ path) others))
      must_choose
  | Choice.Moved { volume; from } ->
    Printf.sprintf
      "작업 공간 폴더를 옮긴 것으로 보입니다. 전에는 %s에 있었고, 그때 쓰던 볼륨은 %s입니다. \
       외장 디스크가 빠져 있어도 이렇게 보입니다.%s"
      from volume must_choose
  | Choice.Removed_keeper { volume; must_copy = _ } ->
    Printf.sprintf "볼륨 %s에 같은 이름으로 전에 있던 Keeper의 파일이 남아 있을 수 있습니다.%s"
      volume must_choose
  | Choice.Copy_unfinished { source; source_present = true; _ } ->
    Printf.sprintf "볼륨 %s의 복사가 끝나지 않았습니다. 원본은 그대로 있습니다.%s" source must_choose
  | Choice.Copy_unfinished { source; source_present = false; _ } ->
    Printf.sprintf "볼륨 %s의 복사가 끝나지 않았고, 이제 원본 볼륨도 보이지 않습니다.%s" source
      must_choose
  | Choice.Missing { volume } ->
    Printf.sprintf
      "이 Keeper가 쓰던 볼륨 %s가 보이지 않습니다. 볼륨을 되살렸으면 답하지 않아도 다음 명령에서 \
       그 볼륨으로 켜집니다."
      volume
;;

let label question answer =
  match (answer : Record.answer), question with
  | Record.Copy, Choice.Copy_unfinished _ -> "처음부터 다시 복사한다"
  | ( Record.Copy
    , (Choice.Shared _ | Choice.Moved _ | Choice.Removed_keeper _ | Choice.Missing _) ) ->
    "여기 파일이 맞다 (복사해서 쓴다)"
  | Record.Start_empty, _ -> "새로 시작한다"
  | Record.Keep, Choice.Removed_keeper _ -> "그 파일을 이어 쓴다"
  | ( Record.Keep
    , ( Choice.Shared _ | Choice.Moved _ | Choice.Copy_unfinished _ | Choice.Missing _ ) ) ->
    "옛 볼륨을 그대로 쓴다"
;;

(* [room] is what a copy takes and what the disk has left. *)
let copying_says ~room ~others =
  let room =
    match room with
    | Ok (taken, left) ->
      Printf.sprintf "디스크가 약 %s 더 들고, 지금 %s 남아 있습니다." (gibibytes taken) (gibibytes left)
    | Error detail -> Printf.sprintf "디스크가 얼마나 더 드는지 읽지 못했습니다(%s)." detail
  in
  Printf.sprintf
    "새 볼륨에 복사하고 그것을 씁니다. %s%s 이 볼륨을 쓰는 다른 게스트가 켜져 있으면 그쪽 Keeper를 \
     먼저 꺼야 합니다. 원본은 그대로 남습니다."
    room
    (if others then " 다른 작업 공간의 파일도 함께 복사될 수 있습니다." else "")
;;

let copying_starts = "복사는 이 Keeper의 다음 샌드박스 명령에서 시작합니다. "

let description ~room question answer =
  match (answer : Record.answer), question with
  | Record.Copy, Choice.Shared _ -> copying_starts ^ copying_says ~room ~others:true
  | ( Record.Copy
    , (Choice.Moved _ | Choice.Removed_keeper _ | Choice.Copy_unfinished _ | Choice.Missing _) ) ->
    copying_starts ^ copying_says ~room ~others:false
  | Record.Start_empty, Choice.Missing _ -> "빈 새 볼륨을 씁니다. 작업 폴더가 비어 있게 됩니다."
  | ( Record.Start_empty
    , ( Choice.Shared _ | Choice.Moved _ | Choice.Removed_keeper _ | Choice.Copy_unfinished _ ) )
    ->
    "빈 새 볼륨을 씁니다. 작업 폴더가 비어 있게 됩니다. 있던 볼륨은 지우지 않습니다."
  | Record.Keep, Choice.Shared _ ->
    "복사하지 않고 이 볼륨을 씁니다. 적힌 작업 공간이 아직 쓰고 있으면 그쪽 Keeper가 이쪽 파일을 \
     읽고, 고치고, 지울 수 있고, 이쪽도 그쪽 파일에 그럴 수 있습니다. 그쪽 사람은 이 선택을 \
     모릅니다."
  | Record.Keep, Choice.Removed_keeper _ -> "이 Keeper가 그 볼륨을 쓰고, 남아 있는 파일로 일합니다."
  | Record.Keep, (Choice.Moved _ | Choice.Copy_unfinished _ | Choice.Missing _) ->
    "복사하지 않고 원본 볼륨을 씁니다. 원본에 다른 작업 공간이 적혀 있으면 한 번 더 묻습니다."
;;

let asking_failed detail = "microvm_volume_question_not_written: " ^ detail

(* [going]: the unfinished copy that is deleted before copying starts again. *)
let volume_question t ~going question =
  let open Result.Syntax in
  let answers = Choice.answers question in
  let room =
    if List.mem Record.Copy answers
    then
      Copying.room ~run:t.run ~available_bytes:t.available_bytes ~timeout_sec:t.timeout_sec
        ~source:(Choice.source question) ~going
    else Error "not asked"
  in
  let* choices =
    List.fold_right
      (fun answer rest ->
         let* rest = rest in
         let+ choice =
           Ask.choice ~choice_id:(Record.answer_to_string answer) ~label:(label question answer)
             ~description:(description ~room question answer) ()
           |> Result.map_error Ask.invalid_choice_to_string
         in
         choice :: rest)
      answers (Ok [])
  in
  Ask.question ~question_id:volume_question_id ~header:"작업 볼륨" ~prompt:(prompt question) ~choices
    ~mode:Ask.Single ~free_text:Ask.Choices_only
  |> Result.map_error Ask.invalid_question_to_string
;;

(* Copying again empties the unfinished copy anyway. *)
let unfinished_question volume =
  let open Result.Syntax in
  let choice choice_id label =
    Ask.choice ~choice_id ~label () |> Result.map_error Ask.invalid_choice_to_string
  in
  let* delete = choice delete_choice_id "지운다" in
  let* leave = choice "leave" "남긴다" in
  Ask.question ~question_id:unfinished_question_id ~header:"덜 된 복사본"
    ~prompt:
      (Printf.sprintf
         "다시 복사하지 않으면 덜 된 복사본 %s를 지금 지울까요? 이 볼륨으로 켠 적은 없습니다. 지우면 \
          디스크를 돌려받습니다."
         volume)
    ~choices:[ delete; leave ] ~mode:Ask.Single ~free_text:Ask.Choices_only
  |> Result.map_error Ask.invalid_question_to_string
;;

(* ── Which question it is ──────────────────────────────────────── *)

let id_prefix = "ask-volume-"

(* The Keeper goes on with the volume it has while this one is open. *)
let other_id_prefix = "ask-other-volume-"

let is_about_volumes ask_id =
  String.starts_with ~prefix:id_prefix ask_id
  || String.starts_with ~prefix:other_id_prefix ask_id
;;

let last_choice_at = function
  | Some { Record.chosen = Some { Record.at; answer = _ }; _ } -> at
  | Some { Record.chosen = None; _ } | None -> ""
;;

let id_family ~prefix parts =
  let text = Yojson.Safe.to_string (`List (List.map (fun part -> `String part) parts)) in
  prefix ^ String.sub Digestif.SHA256.(to_hex (digest_string text)) 0 16 ^ "-"
;;

(* The time of a choice has no parts of a second, so what was chosen counts too. *)
let other_family ~created_at ~record ~current =
  let answer =
    match record with
    | Some { Record.chosen = Some { Record.answer; at = _ }; _ } -> Record.answer_to_string answer
    | Some { Record.chosen = None; _ } | None -> ""
  in
  id_family ~prefix:other_id_prefix [ created_at; answer; last_choice_at record; current ]
;;

(* Answers count only for the question they were given to: the same volumes and
   workspaces, the same Keeper, and no other choice carried out in between. *)
let family t ~record question =
  let about =
    match question with
    | Choice.Shared { volume; others } -> "shared" :: volume :: others
    | Choice.Moved { volume; from } -> [ "moved"; volume; from ]
    | Choice.Removed_keeper { volume; must_copy } ->
      [ "removed_keeper"; volume; string_of_bool must_copy ]
    | Choice.Copy_unfinished { source; copy; source_present; can_keep } ->
      [ "copy_unfinished"; source; copy; string_of_bool source_present; string_of_bool can_keep ]
    | Choice.Missing { volume } -> [ "missing"; volume ]
  in
  id_family ~prefix:id_prefix (t.created_at :: last_choice_at record :: about)
;;

type asked =
  { number : int
  ; ask_id : string
  ; resolution : Ask.resolution
  }

let last_asked ~family rows =
  let number ask_id =
    if String.starts_with ~prefix:family ask_id
    then
      int_of_string_opt
        (String.sub ask_id (String.length family) (String.length ask_id - String.length family))
    else None
  in
  List.fold_left
    (fun last (ask_id, (_, resolution)) ->
       match number ask_id, last with
       | None, _ -> last
       | Some number, Some previous when number <= previous.number -> last
       | Some number, (Some _ | None) -> Some { number; ask_id; resolution })
    None rows
;;

let is_open = function
  | Ask.Open -> true
  | Ask.Answered_by _ | Ask.Withdrawn_because _ -> false
;;

(* A question about something that is no longer so. *)
let withdraw_others ~base_path ~keeper_name ~keep rows =
  List.iter
    (fun (ask_id, (_, resolution)) ->
       if
         is_about_volumes ask_id
         && is_open resolution
         && not (Option.equal String.equal keep (Some ask_id))
       then
         match
           Store.withdraw ~base_path ~keeper_name ~ask_id
             ~reason:"볼륨의 상태가 바뀌어 이 질문은 더 맞지 않습니다." ~now:(Time_compat.now ())
         with
         | Ok () -> ()
         | Error failure ->
           Log.Keeper.warn ~keeper_name "volume question %s was not withdrawn: %s"
             ask_id
             (Store.withdraw_failure_to_string failure))
    rows
;;

let choice_waits ask_id =
  Printf.sprintf
    "microvm_volume_choice_waiting: the operator has to choose this Keeper's work volume in \
     question %s; its sandbox commands run after the answer"
    ask_id
;;

(* A failed copy can change the question from shared files to an unfinished
   destination. Keep the actual request across that change of family. *)
type failure =
  | Copy_failed of { request : string; detail : string }
  | Notice of string

let write_ask ~base_path ~keeper_name ~ask_id ~failure ~context questions =
  let open Result.Syntax in
  let context =
    match failure with
    | None -> context
    | Some (Notice detail) -> context ^ "\n\n" ^ detail
    | Some (Copy_failed { request; detail }) ->
      Printf.sprintf
        "%s\n\n앞 질문에서 선택한 복사를 마치지 못했습니다. 이 질문에서 다시 골라 주세요.\n앞 질문 번호 %s\n%s"
        context request detail
  in
  let* continuation = Keeper_continuation_channel.keeper ~keeper_name in
  let* ask =
    Ask.ask ~ask_id ~keeper_name ~questions ~context ~continuation
      ~asked_at:(Time_compat.now ()) ()
    |> Result.map_error Ask.invalid_ask_to_string
  in
  let+ () = Store.record_ask ~base_path ask in
  Log.Keeper.info ~keeper_name "asked which work volume to use: %s" ask_id
;;

let offered_copy t = function
  | Choice.Copy_unfinished { copy; _ } ->
    if Names.is_copy_work_volume_name ~base_path:t.base_path ~keeper_name:t.keeper_name copy
    then Some copy
    else None
  | Choice.Shared _ | Choice.Moved _ | Choice.Removed_keeper _ | Choice.Missing _ -> None
;;

let ask t ~ask_id ~failure question =
  let open Result.Syntax in
  let unfinished = offered_copy t question in
  let* about_volume = volume_question t ~going:unfinished question in
  let* questions =
    match unfinished with
    | None -> Ok [ about_volume ]
    | Some copy ->
      let+ about_copy = unfinished_question copy in
      [ about_volume; about_copy ]
  in
  write_ask ~base_path:t.base_path ~keeper_name:t.keeper_name ~ask_id ~failure questions
    ~context:
      (Printf.sprintf
         "MASC가 보낸 질문입니다. 답할 때까지 %s의 샌드박스 명령은 실행되지 않고, 다른 Keeper는 계속 \
          일합니다."
         t.keeper_name)
;;

(* {!Keeper_microvm_volume_other_choice}: nothing waits for this answer. *)
let ask_other ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at ~record
      ~rows ~inventory ~failure ~current ~going
  =
  let open Result.Syntax in
  let family = other_family ~created_at ~record ~current in
  let last = last_asked ~family rows in
  let number =
    match last with
    | None -> 1
    | Some { number; ask_id = _; resolution = _ } -> number + 1
  in
  let ask_id = family ^ string_of_int number in
  let* offered = Other.offered ~base_path ~keeper_name ~current ~inventory record in
  (* A failure can describe an earlier copy. The operator may already have
     answered its notice while the copy marker could not be cleared. Only
     the latest question in this family can take effect. *)
  let reported_by_failure ask_id =
    match failure with
    | Some (Copy_failed { request; _ }) -> String.equal request ask_id
    | Some (Notice _) | None -> false
  in
  let superseded =
    match last with
    | Some { ask_id; _ } when reported_by_failure ask_id ->
      "" (* [write_ask] already identifies this answer. *)
    | Some { ask_id; resolution = Ask.Answered_by { answers; _ }; _ } ->
      (match Other.chosen ~offered answers with
       | Other.Chosen _ | Other.Not_offered_now ->
         Printf.sprintf
           "\n\n앞 질문의 선택은 반영되지 않았습니다. 이 질문에서 다시 골라 주세요.\n앞 질문 번호 %s"
           ask_id
       | Other.Nothing_chosen -> "")
    | Some { resolution = Ask.Open | Ask.Withdrawn_because _; _ } | None -> ""
  in
  let copying =
    if List.mem Other.Copy_it offered
    then (
      match inventory with
      | Other.Unconfirmed -> "원본이 있는지 확인한 뒤 복사합니다."
      | Other.Listed _ ->
        "복사는 샌드박스가 다음에 켜질 때 시작하고, 끝날 때까지 이 Keeper의 샌드박스 명령은 실행되지 \
         않습니다. 복사가 실패하면 지금 볼륨으로 계속 일합니다. "
        ^ copying_says ~others:true
            ~room:(Copying.room ~run ~available_bytes ~timeout_sec ~source:current ~going))
    else ""
  in
  let* question = Other.question ~current ~inventory ~copying offered in
  let context =
    match inventory with
    | Other.Unconfirmed ->
      Printf.sprintf
        "MASC가 보낸 질문입니다. %s의 작업 볼륨을 다시 확인한 뒤에만 답을 적용합니다.%s"
        keeper_name superseded
    | Other.Listed _ ->
      Printf.sprintf
        "MASC가 보낸 질문입니다. %s는 답을 기다리지 않고 지금 볼륨으로 계속 일합니다. 답은 이 \
         Keeper의 샌드박스가 다음에 켜질 때 적용됩니다.%s"
        keeper_name superseded
  in
  let+ () = write_ask ~base_path ~keeper_name ~ask_id ~failure [ question ] ~context in
  ask_id
;;

(* As a new question of its family, whatever was asked in it before. *)
let ask_next t ~record ~rows ~failure question =
  let open Result.Syntax in
  let family = family t ~record question in
  let number =
    match last_asked ~family rows with
    | None -> 1
    | Some { number; ask_id = _; resolution = _ } -> number + 1
  in
  let ask_id = family ^ string_of_int number in
  let* () = ask t ~ask_id ~failure question |> Result.map_error asking_failed in
  withdraw_others ~base_path:t.base_path ~keeper_name:t.keeper_name ~keep:(Some ask_id) rows;
  Error (choice_waits ask_id)
;;

(* ── What the answer does ──────────────────────────────────────── *)

let chosen_id ~question_id answers =
  List.find_map
    (fun (answer : Ask.answer) ->
       if String.equal answer.question_id question_id
       then (
         match answer.response with
         | Ask.Chose { choice_ids = [ id ] } -> Some id
         | Ask.Chose { choice_ids = [] | _ :: _ :: _ } | Ask.Wrote _ | Ask.Skipped -> None)
       else None)
    answers
;;

let answer_given question answers =
  Option.bind (chosen_id ~question_id:volume_question_id answers) (fun id ->
    List.find_opt
      (fun answer -> String.equal (Record.answer_to_string answer) id)
      (Choice.answers question))
;;

let delete_unfinished_copy t copy =
  match
    Copying.delete_unfinished ~run:t.run ~timeout_sec:t.timeout_sec ~base_path:t.base_path
      ~keeper_name:t.keeper_name ~copy
  with
  | Ok () -> ()
  | Error detail ->
    (* It stays on the list of leftovers, and the Keeper does not use it. *)
    Log.Keeper.warn ~keeper_name:t.keeper_name "an unfinished copy was not deleted: %s" detail
;;

let asked_so_far ~base_path ~keeper_name =
  match Store.rows_result ~base_path ~keeper_name with
  | Ok Store.Missing_log -> Ok []
  | Ok (Store.Stored_rows rows) -> Ok rows
  | Error error -> Error ("microvm_volume_unknown: " ^ Store.read_error_to_string error)
;;

let has_open_volume_question rows =
  List.exists
    (fun (ask_id, (_, resolution)) -> is_about_volumes ask_id && is_open resolution)
    rows
;;

(* [settle] can return an error because it just published a blocking question.
   Neither kind of failed copy should then publish a second question. *)
let ask_if_nothing_is_asked t ~failure ~source ~last_listing question =
  let open Result.Syntax in
  let { base_path; keeper_name; created_at; _ } = t in
  let asked =
    let* rows = asked_so_far ~base_path ~keeper_name in
    if has_open_volume_question rows
    then Ok ()
    else
      let* record = Record.load ~base_path ~keeper_name in
      match question with
      | None ->
        let+ (_ : string) =
          ask_other ~run:t.run ~available_bytes:t.available_bytes ~timeout_sec:t.timeout_sec
            ~base_path ~keeper_name ~created_at ~record ~rows ~inventory:Other.Unconfirmed
            ~failure ~current:source ~going:None
        in
        ()
      | Some previous ->
        (* Identify the interrupted attempt from the listing that started it.
           Only a fresh boot decision can apply an answer to this question. *)
        let question =
          match
            Choice.decide ~base_path ~keeper_name ~created_at ~record:(Ok record)
              ~listed:(Ok last_listing) ~legacy_claims:(fun () -> Error "not read")
          with
          | Choice.Ask question -> question
          | Choice.Use _ | Choice.Make _ | Choice.Unknown _ -> previous
        in
        ask_next t ~record ~rows ~failure question
  in
  match asked with
  | Ok () -> ()
  | Error detail -> Log.Keeper.info ~keeper_name "%s" detail
;;

(* The same for a copy the Keeper can go on without. [going]: the unfinished copy
   that is deleted once this is asked. *)
let ensure_other_question ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name
      ~created_at ~inventory ~failure ~current ~going ~record
  =
  let open Result.Syntax in
  let* rows = asked_so_far ~base_path ~keeper_name in
  let family = other_family ~created_at ~record ~current in
  match inventory, last_asked ~family rows with
  | Other.Unconfirmed, _ when has_open_volume_question rows -> Ok ()
  | (Other.Listed _ | Other.Unconfirmed), Some { resolution = Ask.Open; _ } -> Ok ()
  | (Other.Listed _ | Other.Unconfirmed),
    (None | Some { resolution = Ask.Answered_by _ | Ask.Withdrawn_because _; _ }) ->
    let+ (_ : string) =
      ask_other ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at ~record
        ~rows ~inventory ~failure ~current ~going
    in
    ()
;;

(* The copy stopped because the record changed under it, or the Keeper was
   removed since: there is nobody to ask for. *)
let removed_since ~before after =
  after <> before
  &&
  match after with
  | Ok (Some { Record.removal = Record.Settled; copying_to = Some _; _ }) -> false
  | Ok
      (Some
        { Record.removal = Record.Settled | Record.Unfinished
        ; copying_to = Some _ | None
        ; _
        })
  | Ok None
  | Error _ -> true
;;

let interrupted = Notice "복사하던 중에 서버가 꺼졌습니다."

type recovery =
  | Continue of failure option
  | Notice_pending of
      { expected : Record.t option
      ; working_on : string
      ; error : string
      }

(* No copy is running here. One the Keeper can go on without holds it up no
   longer, and what is returned says that it stopped. The operator is asked
   first: afterwards nothing on disk says that the copy stopped, and the
   container service may not answer yet, or the server may stop again. *)
let without_stopped_copy ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at
      ~failure
  =
  let open Result.Syntax in
  let* record = Record.load ~base_path ~keeper_name in
  match Record.stopped_while_working ~base_path ~created_at record with
  | None -> Ok (Continue failure)
  | Some { Record.working_on; copy } ->
    let failure = Some (Option.value failure ~default:interrupted) in
    let notify inventory =
      ensure_other_question ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name
        ~created_at ~inventory ~failure ~current:working_on ~going:(Some copy) ~record
    in
    (match Probe.list_apple_volumes ~run ~timeout_sec with
     | Error detail ->
       (* Publishing the interruption is independent of permission to discard
          the copy. There is no evidence yet that the original still exists. *)
       let* () = notify Other.Unconfirmed |> Result.map_error asking_failed in
       Error detail
     | Ok listed when not (List.mem working_on listed) ->
       (* The ordinary volume choice keeps the interrupted destination. *)
       Ok (Continue failure)
     | Ok listed ->
       let* () = Record.require_listed_work_volumes ~base_path ~keeper_name ~listed record in
       (match notify (Other.Listed listed) with
        | Error detail ->
          let error = asking_failed detail in
          Log.Keeper.warn ~keeper_name "%s" error;
          Ok (Notice_pending { expected = record; working_on; error })
        | Ok () ->
          let+ () =
            Copying.go_on_without_copy ~run ~timeout_sec ~base_path ~keeper_name ~created_at ~record
          in
          Continue failure))
;;

(* [spent] names an answer that was tried and did not work out. *)
let rec settle t ~spent ~failure =
  let open Result.Syntax in
  let { run; available_bytes; timeout_sec; base_path; keeper_name; created_at; image; _ } = t in
  let* recovery =
    without_stopped_copy ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at
      ~failure
    |> Result.map_error (fun detail -> "microvm_volume_unknown: " ^ detail)
  in
  let listed = Probe.list_apple_volumes ~run ~timeout_sec in
  let loaded = Record.load ~base_path ~keeper_name in
  (* While the question cannot be recorded, check the original under the
     usual boot rules without clearing anything on disk or applying answers. *)
  let for_choice =
    match recovery with
    | Continue _ -> loaded
    | Notice_pending _ -> Result.map Record.copy_given_up loaded
  in
  let decision =
    Choice.decide ~base_path ~keeper_name ~created_at ~record:for_choice ~listed
      ~legacy_claims:(fun () ->
        let* legacy = Names.work_volume_name ~keeper_name in
        let module Claims = Keeper_sandbox_microvm_volume_claims in
        let* claims =
          Claims.read_apple_volume_workspaces ~run ~timeout_sec
            ~keeper_name ~volume_name:legacy ~image
        in
        let+ departed, _ = Claims.departures ~base_path claims in
        { Choice.paths = claims.claimed; departed })
  in
  match recovery with
  | Notice_pending { expected; working_on; error } ->
    (match decision with
     | Choice.Use volume when loaded = Ok expected && String.equal volume working_on -> Ok volume
     | Choice.Unknown detail -> Error ("microvm_volume_unknown: " ^ detail)
     | Choice.Use _ | Choice.Make _ | Choice.Ask _ -> Error error)
  | Continue failure -> apply_choice t ~spent ~failure ~loaded ~listed decision

and apply_choice t ~spent ~failure ~loaded ~listed decision =
  let open Result.Syntax in
  let { base_path; keeper_name; created_at; _ } = t in
  let* rows = asked_so_far ~base_path ~keeper_name in
  let withdraw_others = withdraw_others ~base_path ~keeper_name in
  match decision with
  | Choice.Unknown detail -> Error ("microvm_volume_unknown: " ^ detail)
  | Choice.Use volume ->
    let* record = loaded in
    let* listed = listed in
    use_or_change t ~spent ~failure ~record ~listed ~rows ~current:volume
  | Choice.Make volume ->
    withdraw_others ~keep:None rows;
    let+ () = Record.note_making ~base_path ~keeper_name ~created_at ~volume in
    volume
  | Choice.Ask question ->
    let* record = loaded in
    let* listed = listed in
    let family = family t ~record question in
    let ask_again ~failure = ask_next t ~record ~rows ~failure question in
    (match last_asked ~family rows with
     | None | Some { resolution = Ask.Withdrawn_because _; _ } -> ask_again ~failure
     | Some { ask_id; resolution = Ask.Open; _ } ->
       withdraw_others ~keep:(Some ask_id) rows;
       Error (choice_waits ask_id)
     | Some { ask_id; resolution = Ask.Answered_by { answers; _ }; _ } ->
       if Option.equal String.equal spent (Some ask_id)
       then ask_again ~failure
       else (
         match answer_given question answers with
         | None ->
           ask_again
             ~failure:(Some (Notice "보기에 있는 답이 아니었습니다. 보기에서 골라 주세요."))
         | Some answer -> carry_out t ~ask_id ~record ~listed ~answers question answer))

(* The volume in use is clear, and the operator may have chosen another one. *)
and use_or_change t ~spent ~failure ~record ~listed ~rows ~current =
  let open Result.Syntax in
  let { base_path; keeper_name; created_at; _ } = t in
  let withdraw_others = withdraw_others ~base_path ~keeper_name in
  let stay ~keep =
    withdraw_others ~keep rows;
    Ok current
  in
  let stay_and_say = function
    | None -> stay ~keep:None
    | Some _ as failure ->
      (match
         ask_other ~run:t.run ~available_bytes:t.available_bytes ~timeout_sec:t.timeout_sec
           ~base_path ~keeper_name ~created_at ~record ~rows ~inventory:(Other.Listed listed)
           ~failure ~current
           ~going:None
       with
       | Ok ask_id -> stay ~keep:(Some ask_id)
       | Error detail ->
         Log.Keeper.warn ~keeper_name "%s" (asking_failed detail);
         stay ~keep:None)
  in
  match last_asked ~family:(other_family ~created_at ~record ~current) rows with
  | None | Some { resolution = Ask.Withdrawn_because _; _ } -> stay_and_say failure
  | Some { ask_id; resolution = Ask.Open; _ } -> stay ~keep:(Some ask_id)
  | Some { ask_id; resolution = Ask.Answered_by { answers; _ }; _ } ->
    if Option.equal String.equal spent (Some ask_id)
    then stay_and_say failure
    else (
      let* offered = Other.offered ~base_path ~keeper_name ~current ~inventory:(Other.Listed listed) record in
      let source = current in
      match Other.chosen ~offered answers with
      | Other.Nothing_chosen -> stay ~keep:None
      | Other.Not_offered_now ->
        stay_and_say (Some (Notice "고른 볼륨이 이제 없습니다. 지금 볼륨을 계속 씁니다."))
      | Other.Chosen Other.Copy_it ->
        copy_in_background t ~ask_id ~source ~record ~last_listing:listed ~question:None
      | Other.Chosen Other.Stay ->
        change_record t ~ask_id ~record ~after:ignore
          (Record.staying ~base_path ~created_at ~volume:current ~shared_with:[])
      | Other.Chosen (Other.Switch_to volume) ->
        change_record t ~ask_id ~record ~after:ignore
          (Record.switching ~base_path ~created_at ~source ~volume)
      | Other.Chosen Other.Start_empty ->
        let* volume = Choice.new_volume ~base_path ~keeper_name ~listed in
        change_record t ~ask_id ~record ~after:ignore
          (Record.starting_empty ~base_path ~created_at ~source:(Some source) ~volume))

and change_record t ~ask_id ~record ~after change =
  let open Result.Syntax in
  let { base_path; keeper_name; _ } = t in
  let* legacy_work = Names.work_volume_name ~keeper_name in
  let* () =
    Record.update ~base_path ~keeper_name ~expected:record (fun record ->
      Some (change ~legacy_work ~at:(Keeper_meta_contract.now_iso ()) record))
  in
  after ();
  settle t ~spent:(Some ask_id) ~failure:None

and carry_out t ~ask_id ~record ~listed ~answers question answer =
  let open Result.Syntax in
  let { base_path; keeper_name; created_at; _ } = t in
  let source = Choice.source question in
  let after () =
    if
      Option.equal String.equal
        (chosen_id ~question_id:unfinished_question_id answers)
        (Some delete_choice_id)
    then Option.iter (delete_unfinished_copy t) (offered_copy t question)
  in
  match (answer : Record.answer) with
  | Record.Copy ->
    copy_in_background t ~ask_id ~source ~record ~last_listing:listed ~question:(Some question)
  | Record.Start_empty ->
    let* volume = Choice.new_volume ~base_path ~keeper_name ~listed in
    change_record t ~ask_id ~record ~after
      (Record.starting_empty ~base_path ~created_at
         ~source:(if List.mem source listed then Some source else None)
         ~volume)
  | Record.Keep ->
    let shared_with =
      match question with
      | Choice.Shared { others; _ } -> others
      | Choice.Moved _ | Choice.Removed_keeper _ | Choice.Copy_unfinished _ | Choice.Missing _ ->
        []
    in
    change_record t ~ask_id ~record ~after
      (Record.staying ~base_path ~created_at ~volume:source ~shared_with)

(* How long a copy takes depends on the files, so no turn waits for it. Without
   a [question] that holds the Keeper up, it goes on when the copy stops. *)
and copy_in_background t ~ask_id ~source ~record ~last_listing ~question =
  let { base_path; keeper_name; created_at; image; _ } = t in
  let key = key ~base_path ~keeper_name in
  let before = Ok record in
  let failed detail =
    Log.Keeper.warn ~keeper_name "%s" detail;
    if not (removed_since ~before (Record.load ~base_path ~keeper_name))
    then (
      (* The operator sees at once that it did not work out. *)
      let failure = Some (Copy_failed { request = ask_id; detail }) in
      match settle t ~spent:(Some ask_id) ~failure with
      | Ok (_ : string) -> ()
      | Error detail ->
        Log.Keeper.info ~keeper_name "%s" detail;
        ask_if_nothing_is_asked t ~failure ~source ~last_listing question)
  in
  let copy () =
    match
      Copying.copy ~run:t.run ~run_helper:t.run_helper ~available_bytes:t.available_bytes
        ~timeout_sec:t.timeout_sec ~base_path ~keeper_name ~created_at
        ~now:Keeper_meta_contract.now_iso ~source ~image ~expected:record
        ~while_working:(Option.is_none question)
    with
    | Ok copy ->
      Log.Keeper.info ~keeper_name "work volume %s was copied; the next boot uses %s" source
        copy
    | Error detail -> failed detail
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> failed ("microvm_volume_copy_failed: " ^ Printexc.to_string exn)
  in
  (* What a job raises would stop the server's root switch. *)
  let job () =
    Fun.protect ~finally:(fun () -> release key) (fun () ->
      try copy () with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        Log.Keeper.warn ~keeper_name "the failed copy of volume %s was not asked about: %s" source
          (Printexc.to_string exn))
  in
  if not (claim key)
  then Error copy_is_running
  else
    match t.in_background job with
    | Ok () -> Error copy_is_running
    | Error detail ->
      release key;
      Error ("microvm_volume_copy_failed: " ^ detail)
;;

let for_boot t =
  if is_running (key ~base_path:t.base_path ~keeper_name:t.keeper_name)
  then Error copy_is_running
  else settle t ~spent:None ~failure:None
;;

let waiting ~base_path ~keeper_name =
  if is_running (key ~base_path ~keeper_name)
  then Some copy_is_running
  else
    Store.open_asks ~base_path ~keeper_name
    |> List.find_map (fun (ask : Ask.ask) ->
      if String.starts_with ~prefix:id_prefix ask.ask_id
      then Some (choice_waits ask.ask_id)
      else None)
;;

let choose_again ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at =
  let open Result.Syntax in
  let nothing_to_choose detail = Error ("microvm_volume_nothing_to_choose: " ^ detail) in
  match waiting ~base_path ~keeper_name with
  | Some reason -> Error reason
  | None ->
    let* recovery =
      without_stopped_copy ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at
        ~failure:None
    in
    let* failure =
      match recovery with
      | Continue failure -> Ok failure
      | Notice_pending { error; _ } -> Error error
    in
    let* record = Record.load ~base_path ~keeper_name in
    let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
    let* () =
      Record.require_listed_work_volumes ~base_path ~keeper_name ~listed
        (Record.of_this_folder ~base_path record)
    in
    let in_use =
      match record with
      | Some
          { Record.used = Some { Record.volume; keeper_created_at; state = Record.In_use }
          ; copying_to = None
          ; removal = Record.Settled
          ; workspace
          ; _
          } ->
        if
          String.equal keeper_created_at created_at
          && String.equal workspace (Record.workspace_of ~base_path)
          && List.mem volume listed
        then Some volume
        else None
      | Some
          { Record.used = Some { Record.state = Record.In_use | Record.Making; _ } | None
          ; copying_to = Some _ | None
          ; removal = Record.Settled | Record.Unfinished
          ; _
          }
      | None -> None
    in
    (match in_use with
     | Some current ->
       let* rows = asked_so_far ~base_path ~keeper_name in
       (match last_asked ~family:(other_family ~created_at ~record ~current) rows with
        | Some { ask_id; resolution = Ask.Open; _ } -> Ok ask_id
        | None | Some { resolution = Ask.Answered_by _ | Ask.Withdrawn_because _; _ } ->
          let+ ask_id =
            ask_other ~run ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at
              ~record ~rows ~inventory:(Other.Listed listed) ~failure ~current ~going:None
            |> Result.map_error asking_failed
          in
          withdraw_others ~base_path ~keeper_name ~keep:(Some ask_id) rows;
          ask_id)
     | None ->
       nothing_to_choose
         "this Keeper has not started on a work volume that is recorded and still there; when a \
          volume has to be chosen, its next sandbox command asks")
;;
